# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

Git 2.98.0 is published as [`release-1b8bfcc`](https://github.com/laputa-systems/git-build/releases/tag/release-1b8bfcc292d62f7238572bd54a50c4ae178d6b14); see the campaign below. Next: move consumers to it, which needs owner approval. Every consumer pin still names 2.56.0.

C1–C3 delivered verified CoW worktrees. C4 remains waived, including the
quiet-host APFS performance rerun. C5 requires archive and native
filesystem qualification for every release and Git upgrade.

Git 2.56.0 with verified CoW is published. All three downloaded archives
passed native parity and hardening. The `joshuarli/usr` installer pins these
assets and its Claude Code worktree hook enables CoW with the managed Git.
The installed hook passed creation, edit isolation, opt-out, and cleanup
checks on Sentry and m1-max (APFS) and Threadripper (reflink-enabled XFS).
Lisa passed the same checks with ordinary checkout on its root filesystem.
[Prerelease](https://github.com/laputa-systems/git-build/releases/tag/release-877cea1c2c661769bdad708d83bcb2531b4d54ad) ·
[Consumer pin](https://github.com/joshuarli/usr/commit/ffcd6503d1f258cd2e17cb3d190a4a84c12cc785)

The APFS lifecycle measurement in the follow-up implementation commit
found that CoW cut checkout allocation by about 96% for the sampled
lane. Generated Cargo output dominated allocation after building and
testing.

The project is in maintenance mode after release `877cea1`. The recorded
ctrs lane lifecycle used 17.63 MiB for an ordinary checkout and 0.67 MiB
for a CoW checkout; build and tests added 138.98 MiB, with 32 KiB residual
after cleanup. Generated build output is now the dominant storage cost,
not tracked-checkout duplication. Investigate build and cache lifecycles
in consumers' build tooling, separately from Git's tracked-file contract.

HTTPS transport (STUF-127) adds `git-remote-http` with a static libcurl on
rustls-ffi and the `laputa-systems/graviola` provider, and replaces the
"HTTPS must fail" check with `tests/https-remote.sh`. See
[HTTPS transport](#https-transport). The 2.98.0 release carries it; consumers
that kept distribution Git only for HTTPS can move to it once approved.

## Campaign: Git 2.98.0 upgrade (xgit lane J)

Owner direction 2026-12-23: rebase this distribution onto upstream Git v2.98.0, commit `dec13ab65fd1479d0d70a320aeac692fd289dcf2`, within the Tier 2 [xgit campaign](https://github.com/laputa-systems/xgit/blob/main/docs/git-build-upgrade.md). The source upgrade is done and released. The detailed J0–J4 contract is maintained in xgit; this repository owns the actual rebase and qualification.

Keep existing 2.56.0 archives as rollback/regression oracles. Verify the signed 2.98 release archive and its SHA256 and byte count before changing the source lock. Rebase all local patches, particularly verified CoW and Rust/C interfaces, native TLS CA/pin policy and relocatable prefix/help; remove only proven upstream-equivalent changes. Build with upstream Rust enabled and the current pinned toolchain unless owner approves a change. Run the existing runtime, native APFS/XFS CoW, TLS, HTTP backend, archive/relocation and three-target static PIE/hardening checks. Qualify separate upstream `WITH_BREAKING_CHANGES=YesPlease` build as Git 3.0 preview: SHA-256, reftable, main, explicit bare discovery, overrides and documented removals. Preserve 2.98 normal defaults in production. Test all hash/ref combinations. No new CI changes or performance optimization for xgit before its full correctness gate.

J0–J4 results:

- The archive's SHA-256 matches kernel.org's `sha256sums.asc`, and its files equal the pinned commit's tree plus the generated `configure` and `version` files. `git-2.98.0.tar.sign` is a good signature on the uncompressed archive by Junio C Hamano's key 96E07AF25771955980DAD10020D04E5A713660A7, taken from the `junio-gpg-pub` tag in git/git.
- All patches are kept. Only the `unpack-trees.c` part of `worktree-cow.patch` needed rework.
- `make verify` and `make verify-cow` pass on macOS arm64 (APFS) and on Linux arm64 and amd64 (reflink XFS on a virtual disk in disposable VMs). The CoW suite now runs with files and reftable refs.
- The preview build (`make compile WITH_BREAKING_CHANGES=YesPlease`) passes the runtime and CoW suites on macOS arm64. It defaults to SHA-256, reftable and `main`, and configuration and command-line options override each. It refuses implicitly discovered bare repositories unless `safe.bareRepository=all`; `--git-dir` and `GIT_DIR` still work, so callers such as Niceforge must name bare paths explicitly.
- The preview drops `whatchanged`, `pack-redundant`, `name-rev --stdin`, `.git/remotes`, `core.commentString=auto` and writing symlink refs.
- J4: the release tag and all three manifests name `1b8bfcc`, and the downloaded files match `SHA256SUMS`. On each release archive the workflow passed the runtime, HTTPS, relocation and native CoW suites, on APFS and on reflink XFS. The downloaded macOS archive passed `make verify` and `make verify-cow` again on another Mac.

Publish/hand off qualified immutable archives using the existing release contract; do not advance consumers until qualified and approved. Feed exact tag/checksums and test evidence to xgit. On actual Git 3.0 release, repeat upgrade qualification before xgit's final correctness gate closes.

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

For each Git version bump, rebase `patches/worktree-cow.patch` against the
new source pin. Compare an upstream replacement with the same parity
suite before dropping the patch.

Build all three targets with `make build TARGET=<triple>`. On each
target OS run the following command with the release archive in
`OUT_DIR` and a mounted APFS or reflink-enabled XFS volume.

```sh
make verify-cow TARGET=<triple> OUT_DIR=<archives> COW_TEST_ROOT=<mountpoint>
```

The target verifies the archive, extracts it, and runs runtime tests
and native CoW parity on the extracted Git. The suite requires a C
compiler and Python 3.9 or later. It probes native cloning independently,
requires successful verified clones, and checks raw inventory and
metadata for SHA-1 and SHA-256 with files and reftable refs. The suite also covers injected clone
failure, donor changes, required filters, physical extent sharing, and
clone-then-restore races. When qualifying an upstream replacement, adapt the
assertions to its native clone telemetry.

The release workflow runs `scripts/verify-cow-on-volume.py` for every
matrix target before uploading assets for publication. To reproduce
on a native host, set `TARGET` and `OUT_DIR` and run the script. It creates
a disposable APFS image on macOS or loop-mounts a disposable XFS image
with `reflink=1` on Linux. Linux requires `xfsprogs`, mount privileges and a
virtual machine that `systemd-detect-virt --vm` recognizes: the script refuses
a physical host, because XFS on a loop device exhausted a shared host's PIDs.

### Verify publication and consumer rollout

1. Dispatch the release on the default branch after its required CI jobs
   succeed. Check that the release tag and all three manifests name the
   qualified source revision. Verify downloaded assets with the published
   `SHA256SUMS` and run `make verify-cow` on those archives.
2. Update the Git entry in `usr/tools/sync/tools.lock.json` with the
   qualified release and asset digests. Install the pinned Git through
   `sh sync tools git` in `usr` and verify the binary resolved by the
   agent harness.
3. Exercise the harness create and cleanup paths with the installed Git
   on a supported filesystem. Check that the destination is absent before
   creation and that Trace2 reports verified clones. Repeat with
   `worktree.cow=false` to check the opt-out.

## HTTPS transport

STUF-127 lifted the SSH-only product decision: HTTPS-fetching Dockerfile
stages kept distribution Git because this build had no remote helper. STUF-148
removes OpenSSL from fleet products, so the TLS stack follows the shared musl
image's direction instead of linking a system library:

- rustls-ffi 0.15.7 from crates.io, patched by
  `patches/rustls-ffi/0001-graviola-provider.patch` to use rustls-graviola and
  graviola from `laputa-systems/graviola` at the revision its `Cargo.lock`
  pins. The patch matches stuff's `docker/musl/rustls/` recipe on
  `fix/stuf148-graviola-libcurl`. `scripts/check-rustls-graph.sh` fails the
  build when another provider, an OpenSSL binding, or crates.io Graviola
  enters the graph.
- curl 8.23.0 with `laputa-systems/curl` commits `467e480` and `ab5fbcb`
  (`CURLOPT_CAPATH` for Rustls) and `1cbfbad` (`CURLOPT_PINNEDPUBLICKEY`), so
  `http.sslCAPath` and `http.pinnedPubkey` work. Only HTTP and HTTPS are built.
- `patches/http-native-ca.patch` makes Git request the platform verifier when
  no CA file or directory is configured, because libcurl has no CA default.

`tests/https-remote.sh` runs from `test/runtime.sh`, so every build and
`make verify` exercise it. Offline, a loopback listener proves the default
configuration sends a TLS handshake and that an unloadable CA file or empty CA
directory fails before one. Online, it clones the public
`https://github.com/laputa-systems/git-build.git`; CI has no credentials for a
private repository. It also requires certificate rejection for an unrelated
root and pin rejection for a wrong `http.pinnedPubkey`.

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
