# git-minimal-musl-static

`make clean` removes local release and package outputs and preserves fetched sources.

Minimal Git for macOS arm64 and static Linux musl. Linux builds in the shared musl-toolchain image
(clang, musl and zlib built without GCC) and ships hardened static PIE; macOS uses system Clang and keeps
iconv for filename normalization. Both ship HTTPS through `git-remote-http`,
linked against a static libcurl (HTTP and HTTPS only) whose TLS backend is
rustls-ffi with the `laputa-systems/graviola` provider; `scripts/build-tls.sh`
builds it on both platforms. Both omit Expat, gettext, Perl,
Python, Tcl/Tk, and Gitweb. Linux uses musl's built-in iconv for checkout
encoding. Both build Git's Rust static library with the
channel pinned in `rust-toolchain.toml`. macOS uses rustup and the Linux
builder includes Cargo and both musl targets.

```sh
make build TARGET=aarch64-apple-darwin   # fetch, compile, and package into out/
make build TARGET=x86_64-unknown-linux-musl   # or aarch64-unknown-linux-musl; needs Docker
make verify TARGET=...            # checksums, manifest, archive contents, runtime test
make verify-cow TARGET=... COW_TEST_ROOT=...  # archive verification and native CoW parity
make fetch                        # download and verify the trimmed Git source into src/
make package TARGET=...           # archive and manifest from an existing dist/<target>
make lint                         # shell syntax, sources.lock.json, release audit
make clean
sh scripts/qualify-binaries.sh dist/aarch64-apple-darwin
sh test/runtime.sh                # needs Python 3 and GIT_BIN_DIR=<prefix>/bin
```

Invariants: `sources.lock.json` is the only place the Git and zlib versions,
URLs, and digests are written; `scripts/source-lock.sh` reads it with `jaq` for
`Makefile`, `Dockerfile` build arguments, `scripts/*`, and `test/runtime.sh`. Every target ships the same relocatable prefix: `bin/` with `git`, `git-shell`, `scalar`, and `git-receive-pack`/`git-upload-archive`/`git-upload-pack` symlinks to `git`; `libexec/git-core/` with `git-shell`, `git-sh-i18n--envsubst`, the `git-http-backend` CGI executable, `git-remote-http` and its `git-remote-https` symlink, the `git-submodule` script, the `git-merge-octopus`/`git-merge-resolve`/`git-merge-one-file` merge strategy scripts, `git-sh-setup`/`git-sh-i18n`, and `git-upload-pack`/`git-receive-pack`/`git-upload-archive`/`git-submodule--helper` symlinks to `git`; and `share/git-core/templates/` with the upstream init templates. Git is built with `RUNTIME_PREFIX`, so the prefix works under any directory name; consumers add `<prefix>/bin` to `PATH`. Never
link OpenSSL, LibreSSL, ring, AWS-LC, or a system libcurl, and never compile in
a CA bundle (STUF-148): `scripts/check-rustls-graph.sh` rejects any Rust crypto
provider other than the pinned Graviola fork, and `patches/http-native-ca.patch`
selects the platform verifier when no CA file or directory is configured.
`tests/https-remote.sh` qualifies the transport offline and against public GitHub.

To upgrade Git, follow C5 in [docs/roadmap.md](docs/roadmap.md). Rebase the
worktree patch against the new source pin, build and verify all three targets,
and run native CoW parity on APFS and reflink-enabled XFS using the extracted archives.

`test/runtime.sh` also exercises bare-remote clone/push/fetch/merge/rebase,
octopus rebase replay, submodule add/update/status, and smart HTTP discovery
and upload-pack through CGI.
`make verify` reruns it against each extracted archive.

Releases come from `.github/workflows/release.yml` (manual dispatch, three
matrix targets, `git-<version>-<target>.tar.xz` and `.manifest.json` assets,
verified `SHA256SUMS`); `sh scripts/audit-release.sh` checks the workflow
contract. The manifest format lives in `scripts/package.sh`. The Linux
`Dockerfile` builds from the shared musl-toolchain image and emits
`linker-trace`, which the release job passes to the static ELF check.

The roadmap, [docs/roadmap.md](docs/roadmap.md), holds all current and future work; its Status is the resume point.
