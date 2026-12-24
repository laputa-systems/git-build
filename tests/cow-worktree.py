from __future__ import annotations

import json
import os
import re
import stat
import subprocess
import sys
from collections.abc import Mapping
from pathlib import Path

git, workspace = sys.argv[1:]
root = Path(workspace)
env = {
    key: value for key, value in os.environ.items()
    if not key.startswith(("GIT_", "XDG_CONFIG_"))
}
env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
           GIT_TRACE2_EVENT_NESTING="10", LC_ALL="C")
fallback_path = os.pathsep.join((os.defpath, "/usr/sbin:/sbin"))
env["PATH"] = os.pathsep.join(
    (str(Path(git).absolute().parent), env.get("PATH", fallback_path))
)
macos = sys.platform == "darwin"


def run(
    *args: str | bytes | Path, ok: bool = True,
    extra_env: Mapping[str, str] | None = None,
    input_bytes: bytes | None = None,
) -> bytes:
    result = subprocess.run(
        args, env=env | dict(extra_env or {}), capture_output=True, check=False, timeout=60, input=input_bytes,
    )
    assert (result.returncode == 0) == ok, (args, result.stderr.decode(errors="replace"))
    return result.stdout


def inventory(path: Path) -> dict[str, tuple[int, object]]:
    files: dict[str, tuple[int, object]] = {}
    for child in path.iterdir():
        if child.name == ".git":
            continue
        info = child.lstat()
        value: object
        if stat.S_ISLNK(info.st_mode):
            value = os.readlink(child)
        elif stat.S_ISDIR(info.st_mode):
            value = inventory(child)
        elif stat.S_ISREG(info.st_mode):
            value = child.read_bytes()
        else:
            raise AssertionError(f"unexpected file type in {child}")
        files[child.name] = (info.st_mode, value)
    return files


def trace_counts(trace: Path, category: str) -> dict[str, int]:
    events = [json.loads(line) for line in trace.read_text().splitlines()]
    return {event["key"]: int(event["value"]) for event in events
            if event.get("category") == category and event["event"] == "data"}


def acl(path: Path) -> list[bytes]:
    return run("ls", "-lde", path).splitlines()[1:]


def index_version(worktree: Path) -> int:
    index = run(git, "-C", worktree, "rev-parse", "--git-path", "index").strip()
    with Path(os.fsdecode(index)).open("rb") as stream:
        header = stream.read(8)
    assert header[:4] == b"DIRC"
    return int.from_bytes(header[4:], "big")


def init(repo: Path, ref_format: str, object_format: str) -> None:
    run(git, "init", f"--ref-storage-format={ref_format}", f"--object-format={object_format}", repo)
    assert (repo / ".git/reftable").is_dir() == (ref_format == "reftable"), ref_format


def check_parity(ref_format: str, object_format: str) -> None:
    base = root / ref_format / object_format
    base.mkdir(parents=True)
    src = base / "source"
    stock = base / "stock"
    cow = base / "cow"

    def source(
        *args: str | bytes | Path, ok: bool = True,
        extra_env: Mapping[str, str] | None = None,
    ) -> bytes:
        return run(git, "-C", src, *args, ok=ok, extra_env=extra_env)

    init(src, ref_format, object_format)
    source("config", "user.email", "cow@example.test")
    source("config", "user.name", "CoW Test")
    source("config", "core.autocrlf", "false")
    source("config", "core.filemode", "true")

    (src / "clean" / "nested").mkdir(parents=True)
    (src / "mixed").mkdir()
    (src / "batch").mkdir()
    (src / ".gitattributes").write_text(
        "auto text=auto\ncrlf text eol=crlf\nident ident\nwide working-tree-encoding=UTF-16LE\n"
    )
    (src / ".gitignore").write_text("ignored\n")
    files = {
        "clean/nested/executable": b"#!/bin/sh\nexit 0\n",
        "clean/plain": os.urandom(16417),
        "mixed/shared": os.urandom(17003),
        "large": os.urandom(4 * 1024 * 1024),
        "mixed/line\nbreak": b"newline in path\n",
        "dirty": b"committed\n",
        "staged": b"index must not win\n",
        "deleted": b"object must be restored\n",
        "auto": b"automatic\ntext\n",
        "crlf": b"DOS\r\nlines\r\n",
        "ident": b"$Id$\n",
        "wide": "snowman ☃\n".encode("utf-16le"),
    }
    for number in range(160):
        files[f"batch/{number:03}.txt"] = f"committed batch entry {number}\n".encode()
    for name, contents in files.items():
        (src / name).write_bytes(contents)
    (src / "clean/nested/executable").chmod(0o755)
    (src / "link").symlink_to("clean/plain")
    (src / "clean/relative-link").symlink_to("plain")
    source("add", ".")
    source("commit", "-qm", "fixture")
    commit = source("rev-parse", "HEAD").strip()
    source("update-index", "--add", "--cacheinfo", b"160000," + commit + b",submodule")
    source("commit", "-qm", "add gitlink")

    source("worktree", "add", "--detach", stock, "HEAD")
    for name in ("auto", "crlf", "ident", "wide"):
        (src / name).write_bytes((stock / name).read_bytes())
    (src / "dirty").write_bytes(b"modified!\n")
    (src / "staged").write_bytes(b"staged dirty bytes\n")
    source("add", "staged")
    (src / "deleted").unlink()
    (src / "mixed/ignored").mkdir()
    (src / "mixed/ignored/litter").symlink_to(src)
    (src / "untracked").write_text("foreign\n")
    if macos:
        run("xattr", "-w", "com.example.cow", "donor only", src / "clean/plain")
        run("chflags", "hidden", src / "clean/plain")
        run("chmod", "+a", "everyone allow read", src / "clean/plain")
        run("xattr", "-w", "com.example.cow", "donor directory", src / "clean/nested")

    reused = set(files) - {"dirty", "staged", "deleted"}
    for name in reused:
        os.utime(src / name, (1_700_000_000, 1_700_000_000))

    original = inventory(src)
    original_index = (src / ".git/index").read_bytes()
    trace = base / "trace.json"
    source("worktree", "add", "--cow", "--detach", cow, "HEAD",
           extra_env={"GIT_TRACE2_EVENT": str(trace)})
    assert inventory(cow) == inventory(stock), "raw checkout differs from stock"
    assert inventory(src) == original, "CoW creation changed source files"
    assert (src / ".git/index").read_bytes() == original_index, "source index changed"

    counts = trace_counts(trace, "worktree-cow")
    expected_shared = len(files) - 2 + int(macos)
    assert counts.get("verified", 0) >= expected_shared, counts
    assert index_version(cow) == 4
    if macos:
        assert counts.get("directories", 0) >= 1, "clean subdirectory was not cloned"
        for name in ("clean", "clean/nested", "clean/plain", "mixed/shared"):
            assert run("xattr", cow / name) == run("xattr", stock / name), name
            assert (cow / name).stat().st_flags == (stock / name).stat().st_flags, name
            assert acl(cow / name) == acl(stock / name), name

    for name in files:
        donor = src / name
        if donor.exists():
            assert not (cow / name).samefile(donor), f"hardlinked {name}"
    index = run(git, "-C", cow, "ls-files", "--debug")
    inodes = list(map(int, re.findall(rb"\bino: (\d+)", index)))
    assert len(inodes) == len(files) + 5
    assert sum(value != 0 for value in inodes) >= len(files) + 4
    for name in ("clean/plain", "mixed/shared"):
        assert (cow / name).stat().st_ino & 0xFFFFFFFF in inodes
    for name in reused:
        assert (cow / name).stat().st_mtime_ns == (src / name).stat().st_mtime_ns, name
    status_trace = base / "status.json"
    status = run(git, "-C", cow, "status", "--porcelain",
                 extra_env={"GIT_TRACE2_EVENT": str(status_trace)})
    assert not status
    assert trace_counts(status_trace, "index")["refresh/sum_scan"] < len(files)

    def extent(path: Path, offset: int) -> tuple[int, int]:
        physical, flags = run(root / "cow-blocks", path, str(offset)).split()
        return int(physical), int(flags)

    for offset in (1 << 20, 3 << 20):
        source_extent = extent(src / "large", offset)
        clone_extent = extent(cow / "large", offset)
        assert source_extent[0] == clone_extent[0], (offset, source_extent, clone_extent)
        if not macos:
            assert clone_extent[1] & 0x2000, (offset, clone_extent)

    large = (src / "large").read_bytes()
    large_offset = 2 << 20
    destination_byte = bytes([large[large_offset] ^ 0x5a])
    source_byte = bytes([large[large_offset] ^ 0xa5])
    with (cow / "large").open("r+b") as stream:
        stream.seek(large_offset)
        stream.write(destination_byte)
    assert (src / "large").read_bytes() == large, "destination write changed the donor"
    with (src / "large").open("r+b") as stream:
        stream.seek(large_offset)
        stream.write(source_byte)
    assert (cow / "large").read_bytes()[large_offset:large_offset + 1] == destination_byte, \
        "donor write changed the clone"
    (src / "large").write_bytes(large)

    (cow / "clean/plain").write_bytes(b"private write\n")
    assert inventory(src) == original, "private write changed source files"

    dests = base / "existing"
    dests.mkdir()
    (dests / "directory").mkdir()
    (dests / "empty").mkdir()
    (dests / "directory/sentinel").write_text("keep directory\n")
    (dests / "file").write_text("keep file\n")
    (dests / "link").symlink_to("empty")
    (dests / "dangling").symlink_to("missing")
    before = inventory(dests)
    registered = source("worktree", "list", "--porcelain")
    for name in before:
        source("worktree", "add", "--cow", "--detach", "--force",
               dests / name, "HEAD", ok=False)
        assert (dests / "empty").is_dir() and not list((dests / "empty").iterdir())
        assert inventory(dests) == before, f"existing destination changed: {name}"
        assert source("worktree", "list", "--porcelain") == registered

    target = source("rev-parse", "HEAD").strip()
    stock_inventory = inventory(stock)
    source("worktree", "remove", "--force", cow)
    source("worktree", "remove", stock)
    source("commit", "-qam", "move donor away from target")
    nearby = base / "nearby"
    trace = base / "nearby.json"
    source("worktree", "add", "--cow", "--detach", nearby, target,
           extra_env={"GIT_TRACE2_EVENT": str(trace)})
    assert inventory(nearby) == stock_inventory
    assert trace_counts(trace, "worktree-cow").get("verified", 0) >= 3

    source("config", "worktree.cow", "true")
    configured = base / "configured"
    trace = base / "configured.json"
    source("-c", "index.version=2", "worktree", "add", "--detach", configured, target,
           extra_env={"GIT_TRACE2_EVENT": str(trace)})
    assert inventory(configured) == stock_inventory
    assert trace_counts(trace, "worktree-cow").get("verified", 0) >= 3
    assert index_version(configured) == 2

    disabled = base / "disabled"
    disabled.mkdir()
    trace = base / "disabled.json"
    source("worktree", "add", "--no-cow", "--detach", disabled, target,
           extra_env={"GIT_TRACE2_EVENT": str(trace)})
    assert inventory(disabled) == stock_inventory
    assert not trace_counts(trace, "worktree-cow")
    for label, options in (
        ("no-checkout", ("--no-checkout", "--detach")),
        ("orphan", ("--orphan", "-b", "unborn")),
    ):
        empty = base / label
        trace = base / f"{label}.json"
        source("worktree", "add", *options, empty,
               extra_env={"GIT_TRACE2_EVENT": str(trace)})
        assert inventory(empty) == {}, label
        assert not trace_counts(trace, "worktree-cow"), label
        assert not run(git, "-C", empty, "ls-files"), label
        if label == "orphan":
            assert run(git, "-C", empty, "symbolic-ref", "HEAD") == b"refs/heads/unborn\n"
            run(git, "-C", empty, "rev-parse", "--verify", "HEAD", ok=False)
        else:
            assert run(git, "-C", empty, "rev-parse", "HEAD") == source("rev-parse", "HEAD")

    source("config", "--unset", "worktree.cow")

    if macos:
        inherited = base / "inherited"
        inherited.mkdir()
        run("chmod", "+a", "everyone allow read,list,search,file_inherit,directory_inherit",
            inherited)
        inherited_stock = inherited / "stock"
        inherited_cow = inherited / "cow"
        trace = base / "inherited.json"
        source("worktree", "add", "--detach", inherited_stock, target)
        source("worktree", "add", "--cow", "--detach", inherited_cow, target,
               extra_env={"GIT_TRACE2_EVENT": str(trace)})
        assert inventory(inherited_stock) == inventory(inherited_cow)
        assert acl(inherited_stock / "clean/plain")
        assert acl(inherited_stock / "clean/plain") == acl(inherited_cow / "clean/plain")
        assert trace_counts(trace, "worktree-cow").get("verified", 0) >= 3

    def compare_fallback(label: str, extra_env: Mapping[str, str] | None = None) -> None:
        fallback = base / label
        stock_path = base / f"{label}-stock"
        trace = base / f"{label}.json"
        source("worktree", "add", "--detach", stock_path, "HEAD", extra_env=extra_env)
        source("worktree", "add", "--cow", "--detach", fallback, "HEAD",
               extra_env=dict(extra_env or {}) | {"GIT_TRACE2_EVENT": str(trace)})
        assert inventory(fallback) == inventory(stock_path), label
        assert trace_counts(trace, "worktree-cow") == {"compatibility_fallback": 1}, label

    compare_fallback("explicit-git-dir", {"GIT_DIR": str(src / ".git")})
    source("replace", "HEAD:dirty", "HEAD:staged")
    compare_fallback("replacement")
    source("replace", "-d", "HEAD:dirty")
    grafts = src / ".git/info/grafts"
    grafts.touch()
    compare_fallback("grafts")
    grafts.unlink()
    source("sparse-checkout", "set", "clean")
    compare_fallback("sparse")
    source("sparse-checkout", "disable")

    unique_blob = source("hash-object", "-w", "untracked").strip()
    unique_tree = run(git, "-C", src, "mktree",
                      input_bytes=b"100644 blob " + unique_blob + b"\tunique\n").strip()
    unique_commit = source("commit-tree", unique_tree, "-m", "no matching donor")
    trace = base / "no-donor.json"
    no_donor = base / "no-donor"
    source("worktree", "add", "--cow", "--detach", no_donor, unique_commit.strip(),
           extra_env={"GIT_TRACE2_EVENT": str(trace)})
    assert inventory(no_donor) == {"unique": (stat.S_IFREG | 0o644, b"foreign\n")}
    assert trace_counts(trace, "worktree-cow") == {"no_usable_donor": 1}
    source("worktree", "remove", no_donor)

    source("config", "uploadpack.allowFilter", "true")
    partial = base / "partial"
    run(git, "clone", "--no-checkout", "--filter=blob:none", src.as_uri(), partial)
    trace = base / "partial.json"
    missing = base / "promisor"
    run(git, "-C", partial, "worktree", "add", "--cow", "--detach", missing, "HEAD",
        extra_env={"GIT_TRACE2_EVENT": str(trace)})
    assert trace_counts(trace, "worktree-cow") == {"compatibility_fallback": 1}
    run(git, "-C", partial, "reset", "--hard", "HEAD")
    assert inventory(missing) == inventory(partial)

    trace = base / "cached.json"
    cached = base / "cached"
    run(git, "-C", partial, "worktree", "add", "--cow", "--detach", cached, "HEAD",
        extra_env={"GIT_TRACE2_EVENT": str(trace)})
    assert inventory(cached) == inventory(missing)
    assert trace_counts(trace, "worktree-cow").get("verified", 0) >= 3


def check_hardening(ref_format: str, object_format: str, case: str) -> None:
    base = root / ref_format / object_format / case
    src, stock, cow = (base / name for name in ("source", "stock", "cow"))
    trace = base / "trace.json"
    extra_env = {"GIT_TRACE2_EVENT": str(trace)}
    prefix = (git,)
    tracked = "tree/tracked" if case == "add" else "tree/leaf"
    init(src, ref_format, object_format)

    def source(*args: str | Path, ok: bool = True) -> bytes:
        return run(git, "-C", src, *args, ok=ok)

    (src / "tree").mkdir()
    path = src / tracked
    path.write_bytes(b"committed donor\n")
    (src / "retain").write_bytes(b"tracked sibling\n")
    if case == "filter":
        (src / ".gitattributes").write_text(f"{tracked} filter=required\n")
    source("add", ".")
    source("-c", "user.name=CoW Test", "-c", "user.email=cow@example.test",
           "commit", "-qm", case)
    if case == "filter":
        source("config", "filter.required.required", "true")
        source("config", "filter.required.clean", "sed s/^smudged://")
        source("config", "filter.required.smudge",
               'printf x >> "$COW_TEST_FILTER_LOG"; printf "smudged:"; cat')
        extra_env["COW_TEST_FILTER_LOG"] = str(base / "cow-filter.log")

    run(git, "-C", src, "worktree", "add", "--detach", stock,
        extra_env={"COW_TEST_FILTER_LOG": str(base / "stock-filter.log")})
    expected = inventory(stock)
    source("worktree", "remove", stock)
    unrelated = base / "unrelated"
    unrelated.write_bytes(b"unrelated sibling\n")
    (src / "unrelated").write_bytes(b"untracked donor file\n")
    if case != "add":
        (src / "tree" / "untracked").touch()
    original = inventory(src)
    donor_index = (src / ".git/index").read_bytes()

    marker = base / "injected"
    if macos and case != "filter":
        extra_env.update(
            DYLD_INSERT_LIBRARIES=str(root / "fault.dylib"),
            COW_TEST_ACTION=case,
            COW_TEST_MARKER=str(marker),
            COW_TEST_PATH=str(path.parent if case == "add" else path),
        )
    elif not macos and case == "restore":
        extra_env.update(
            COW_TEST_ACTION=case,
            COW_TEST_MARKER=str(marker),
            COW_TEST_PATH=str(path),
        )
        prefix = (str(root / "fault"), git)
    elif case == "mutate":
        path.write_bytes(b"mutated donor\n")
    elif case == "symlink":
        path.unlink()
        path.symlink_to("../unrelated")
    elif case == "fail":
        prefix = (str(root / "fault"), git)

    run(*prefix, "-C", src, "worktree", "add", "--cow", "--detach", cow,
        extra_env=extra_env)
    counts = trace_counts(trace, "worktree-cow")
    assert inventory(cow) == expected, (case, counts)
    if (macos and case != "filter") or (not macos and case == "restore"):
        assert marker.read_text() == case
    tree = original["tree"][1]
    assert isinstance(tree, dict)
    if case == "mutate":
        tree[path.name] = (stat.S_IFREG | 0o644, b"mutated donor\n")
        assert counts["verification_rejected"] == 1, counts
    elif case == "restore":
        assert counts["verification_rejected"] == 1, counts
    elif case == "symlink":
        assert path.is_symlink()
        tree[path.name] = (path.lstat().st_mode, "../unrelated")
        assert counts["clone_rejected"] + counts["verification_rejected"] == 1, counts
    elif case == "add":
        tree["foreign"] = (stat.S_IFREG | 0o600, b"donor only\n")
        assert counts["directories"] == 0, counts
    elif case == "fail":
        assert counts["clone_rejected"] == (1 if macos else 2), counts
        assert counts["verified"] == (1 if macos else 0), counts
    elif case == "filter":
        assert counts["filter_fallback"] == 1, counts
        assert (cow / tracked).read_bytes() == b"smudged:committed donor\n"
        assert (base / "cow-filter.log").read_bytes() == (base / "stock-filter.log").read_bytes() == b"x"
        source("config", "filter.required.smudge", "false")
        registered = source("worktree", "list", "--porcelain")
        for option in ("--no-cow", "--cow"):
            failed = base / f"failed{option}"
            source("worktree", "add", option, "--detach", failed, ok=False)
            assert not failed.exists()
            assert source("worktree", "list", "--porcelain") == registered
    assert counts["verified"] > 0 or (not macos and case == "fail"), counts
    assert inventory(src) == original, case
    assert (src / ".git/index").read_bytes() == donor_index, case
    assert unrelated.read_bytes() == b"unrelated sibling\n", case


os.umask(0o022)
for refs in ("files", "reftable"):
    for fmt in ("sha1", "sha256"):
        check_parity(refs, fmt)
        for case in ("mutate", "symlink", "fail", "filter", "restore") + (("add",) if macos else ()):
            check_hardening(refs, fmt, case)
print("native CoW parity and hardening passed for SHA-1 and SHA-256 with files and reftable refs")
