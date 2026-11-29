# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

C1–C5 are closed. All three release archives passed verification, and native
parity passed on APFS and XFS. C5 defines the build, archive, and native parity
checks for future upgrades. C4 measurements are recorded in the implementation
and XFS qualification commits. The owner waived the C4 performance gates,
including the quiet-host APFS rerun.

## Sequence

1. C1 Build with upstream Rust.
2. C2 Write the parity test against stock `git worktree add`.
3. C3 Port verified copy-on-write creation into `git worktree add`.
4. C4 Measure against stock Git and the `git-twig` binary.
5. C5 Carry the patch through Git upgrades.

## Campaign: copy-on-write worktrees

Goal: `git worktree add --cow` creates an ordinary linked worktree whose unchanged tracked files are copy-on-write clones of an existing checkout, verified against the target commit. It ships on two platforms only: macOS on APFS (`clonefile`) and Linux on XFS with `reflink=1` (`FICLONE`). Windows, Btrfs and every other filesystem are out of scope. On any filesystem where cloning fails, Git writes the files as stock `git worktree add` does.

The design comes from [git-twig](https://github.com/leostera/git-twig) at `b199be1e3f0001c88fc4f1bd312b67709d52346f` (MIT). Twig is a separate binary that drives about 20 `git` plumbing subprocesses. The port runs the same algorithm inside Git, so it reads the index, attributes and conversion rules directly and calls `checkout_entry` for paths it cannot share.

The flag is `--cow`. Set `worktree.cow` to true to enable it by default, and
pass `--no-cow` to override it for one checkout. Upstream
[git/git#2317](https://github.com/git/git/pull/2317) proposes `--reflink` and
`worktree.reflink` for whole-checkout cloning followed by `reset --hard`.
The two interfaces use distinct names.

### C1 Build with upstream Rust

Git 2.56 ships an optional Rust static library, `libgitcore.a`, built from
`src/*.rs` with no Cargo dependencies. The Git Makefile says Rust becomes
mandatory in Git 3.0. This build enables it on all three release targets.

- Remove `NO_RUST=YesPlease` from both.
- Build with the toolchain `rust-toolchain.toml` already pins. Add cargo and the `x86_64-unknown-linux-musl` and `aarch64-unknown-linux-musl` targets to the Linux build image.
- Document the Rust toolchain contract in `README.md` and `AGENTS.md`.
  Include the Rust toolchain in the package manifest alongside the C compiler
  or build image.

Done when `make build` and `make verify` pass for all three targets, `scripts/qualify-binaries.sh` still accepts the static PIE Linux binaries, and `test/runtime.sh` passes against each archive.

### C2 Write the parity test against stock `git worktree add`

Add `tests/cow-worktree.sh`. It creates one worktree with stock `git worktree add` and one with `git worktree add --cow` from the same commit, then compares them. It must fail before C3 lands.

Port these cases from twig's `crates/git-twig/tests/SAFETY.md`:

- Exact file bytes, file types, executable bits and symlink targets match the stock worktree. A clean `git status` is not the oracle.
- A dirty, staged or deleted file in the source checkout never reaches the new worktree.
- No file in the new worktree is a hardlink to a source file.
- Writing to a shared file in the new worktree leaves the source file unchanged.
- An existing destination, whether a file, a directory, a symlink or a dangling symlink, stays untouched.
- `text=auto`, `eol=crlf`, `ident` and `working-tree-encoding` files equal stock checkout bytes.
- Ignored and untracked files in the source never appear in the new worktree.
- The new index records stat data, so the first `git status` does not rehash every file.
- On macOS, extended attributes, BSD flags and ACLs match a stock worktree, not the source file.

Run the macOS cases on APFS and the Linux cases on a loop-mounted XFS image
formatted with `mkfs.xfs -m reflink=1`. Each run first probes native cloning
with `clonefile` or `FICLONE`, then checks Git's verified-clone counts.

### C3 Port verified copy-on-write creation into `git worktree add`

Add `patches/worktree-cow.patch`. It adds `--cow` and `worktree.cow` to
`builtin/worktree.c` and a Rust module `src/worktree_cow.rs` linked into
`libgitcore.a`.

The algorithm, with the twig file each step comes from:

1. Choose the source checkout: among registered worktrees on the destination's device, take the one whose `HEAD` tree shares the most blobs with the target tree, checking at most 5 (`donor.rs`).
2. Clone only tracked paths. On APFS, clone a whole directory with one `clonefile` call when every entry in it is tracked, and clone file by file along paths that contain untracked entries (`snapshot.rs`). On XFS, use `FICLONE` per file, across a few threads (`native.rs`).
3. On macOS, remove the source's extended attributes, BSD flags and ACL from each clone, and apply the mode Git would write (`native.rs`).
4. Hash every cloned file and keep it only when the hash equals the target blob. Hash the clone, never the source, so a source edited mid-copy cannot leak in. Use Git's own hashing in-process instead of `git hash-object` workers (`objects.rs`).
5. Where checkout conversion applies, keep a clone only when its bytes equal what `convert_to_working_tree` produces (`checkout.rs`).
6. Write every rejected path with `checkout_entry`, then write the index with the verified files' stat data (`index.rs`).

Keep twig's refusals, which make creation run stock `git worktree add`: sparse checkout, partial clones that would fetch blobs, replace refs, grafts, and the environment overrides `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY` and `GIT_COMMON_DIR`. Submodules stay empty directories, as with stock Git.

Do not port these twig parts: `adopt`, `compact`, `remove`, `windows.rs`, the Btrfs paths, the staging directory under `.git/twigs` (in-process creation follows stock `git worktree add` failure semantics), npm and Scoop packaging, and the benchmark harness. Keep twig's MIT copyright notice in every ported file.

Done when C2 passes on APFS and XFS, `git worktree add` without `--cow` behaves as stock Git, and the Linux build still compiles for musl. Twig 0.6.0 does not compile on musl because of an `ioctl` request type ([leostera/git-twig#13](https://github.com/leostera/git-twig/issues/13)), so check that call in the port.

### C4 Measure against stock Git and the `git-twig` binary

Rerun the [Evidence](#evidence) benchmark on APFS and on an XFS loop image. Compare stock `git worktree add`, `git-twig new` at the pinned revision, and `git worktree add --cow`. Report added space, creation time, and first `git status` time as medians of at least 3 paired rounds on a quiet host.

Done when `--cow` adds no more space than twig and creates worktrees no slower than twig. The port is expected to be faster, because twig spends about half its time hashing through subprocesses. Record the result in the commit that lands C3.

The owner waived these gates for this campaign. Commit `f968eee` records five
paired rounds per repository on APFS and XFS under load. Commit `fe4b072`
records the three-round quiet-host XFS qualification. The APFS measurements
describe performance under load.

### C5 Carry the patch through Git upgrades

Every Git version bump in `sources.lock.json` rebases `patches/worktree-cow.patch` and reruns C2. If upstream merges git/git#2317 or another copy-on-write checkout, compare it with C2 and drop the patch if upstream passes.

Apply the patch to the new pinned release source and regenerate the diff
against that source. Both builders apply the same patch during source
preparation. Run `make build TARGET=<triple>` and `make verify TARGET=<triple>`
for all three targets. Run the archive verification on the target OS.

On macOS, run `make verify-cow COW_TEST_ROOT=<mounted-apfs-volume>`. On Linux,
create a fresh image with `truncate -s 8G <image>`, format it with
`mkfs.xfs -m reflink=1 <image>`, and loop-mount it with
`mount -o loop <image> <mountpoint>`. Give the test user write access to the
mounted root, then run `make verify-cow COW_TEST_ROOT=<mountpoint>` against the
Linux build. The test requires a C compiler for its independent filesystem
probe and Python 3.9 or later for its checkout comparisons. When testing an
upstream replacement, use its flag and adapt the test to observe successful
native cloning. Keep the contents, metadata, and index assertions.

## Evidence

Evaluated on 2026-11-29 on macOS APFS with git-build's Git 2.56.0 and `git-twig` at `b199be1e3f0001c88fc4f1bd312b67709d52346f`.

- Twig's integration suite, 125 tests, passed with `TWIG_TEST_REQUIRE_NATIVE=1`, so a fallback to stock Git would have failed it.
- Twig worktrees of rust-lang/rust (64,959 tracked files) and ziglang/zig (21,705) matched stock worktrees byte for byte, and all 69,841 rust entries matched on type, executable bit and symlink target.
- With a modified tracked file in the source checkout, twig wrote the committed bytes and `git status` was clean.
- Medians of 3 paired rounds on a fresh 8 GiB APFS sparse image. The host load average was about 15 on 18 cores, so treat times as rough.

| Repository | Added space, stock → twig | Creation time, stock → twig |
| --- | --- | --- |
| ziglang/zig | 298 MiB → 9.8 MiB | 6.2 s → 11.4 s |
| rust-lang/rust | 457 MiB → 32 MiB | 29.7 s → 39.1 s |

- `TWIG_TRACE=1` on rust split twig's 31.7 s preparation into 15.3 s cloning and 15.8 s hashing 233 MB through 4 `git hash-object` processes.

To reproduce: shallow-clone both repositories, create an APFS image with `hdiutil create -size 8g -fs APFS -type SPARSE`, attach it with `-nobrowse`, and clone each repository into it. For each round, run `git worktree add -b <branch> <dest> HEAD` and `git-twig new -b <branch> <dest> HEAD`, then `git -C <dest> status --porcelain`. Measure added space with `df -k` on the image after `sync`. Compare trees with `diff -r -x .git`.
