# git-minimal-musl-static

Minimal Git for macOS arm64 and static Linux musl (arm64, amd64), shipped as
a relocatable prefix: `bin/` holds `git`, `git-shell`, `scalar`, and the
`git-receive-pack`/`git-upload-archive`/`git-upload-pack` symlinks to `git`;
`libexec/git-core/` holds the runtime helpers (`git-submodule`,
`git-merge-octopus`, `git-merge-resolve`, and `git-merge-one-file` plus the
`git-sh-setup`/`git-sh-i18n` shell libs, `git-sh-i18n--envsubst`, `git-shell`,
`git-http-backend`, and the dashed helper symlinks); `share/git-core/templates/` holds the
upstream templates `git init` copies. Git is built with `RUNTIME_PREFIX`, so
the prefix can live under any directory name and every consumer resolves
`--exec-path`, templates, and helpers relative to it.

`libexec/git-core/git-remote-http` (with `git-remote-https` linked to it)
clones and fetches over HTTP and HTTPS. It links a static libcurl 8.23.0 whose
TLS backend is rustls-ffi 0.15.7 with the
[`laputa-systems/graviola`](https://github.com/laputa-systems/graviola)
crypto provider; no OpenSSL or other TLS library is linked. libcurl is built
for HTTP/1.1 and HTTPS only, so FTP remotes, HTTP/2, NTLM and `git http-push`
are unavailable. Perl, Python, gettext, Expat, and Gitweb are omitted.

`libexec/git-core/git-http-backend` serves repositories over smart HTTP
through CGI. Invoke it as `git http-backend`. It uses Git's upload-pack
and receive-pack commands without linking libcurl.

`libexec/git-core/git-merge-octopus` and `git-merge-resolve` are Git's merge
strategy shell helpers, with `git-merge-one-file` for resolve's fallback, so
octopus merges and `git rebase --rebase-merges` replay with the packaged Git.

### CA certificates

No CA bundle is compiled in. When neither `http.sslCAInfo` nor
`http.sslCAPath` (or `GIT_SSL_CAINFO`/`GIT_SSL_CAPATH`) is set, Git verifies
servers with the operating system's trust store:

- macOS uses the Security framework, including roots added to the keychains.
- Linux reads `SSL_CERT_FILE` and `SSL_CERT_DIR` when either is set, and
  otherwise the distribution bundle at a standard location such as
  `/etc/ssl/certs/ca-certificates.crt`, `/etc/ssl/cert.pem`, or
  `/etc/pki/tls/certs/ca-bundle.crt`. Install the distribution's CA
  certificates package (or set `SSL_CERT_FILE`) in minimal containers.

A configured CA file or directory replaces the system trust store; Git fails
before the TLS handshake if it cannot load one. `http.pinnedPubkey` is
enforced. Revocation is not checked. Git's Rust static
library builds with the channel pinned in `rust-toolchain.toml`. The macOS
build uses rustup and system Clang. The Linux builder image supplies the pinned
channel, Cargo, and both musl targets.

`git worktree add --cow <path> [<commit-ish>]` shares verified tracked file
data with an existing checkout on APFS or reflink-enabled XFS. Cloned files
are verified against the target blobs in parallel on both filesystems.
Choose a destination that does not exist. Git checks out files normally when
they cannot be shared, including on other filesystems.
Set `git config --global worktree.cow true` to use CoW by default. Pass
`--no-cow` to use the ordinary checkout for one worktree.

To diagnose fallback, set `GIT_TRACE2_EVENT` to an absolute log path and
`GIT_TRACE2_EVENT_NESTING=10`. Inspect the `worktree-cow` events. They report unsupported filesystems,
missing donors, compatibility fallback, and totals for verified clones,
clone rejections, verification rejections, and custom filters.
Verified clones retain the donor's modification time. A new native CoW
checkout uses Git's compressed index format unless an index version is set.

## Install

Get `git-<version>-<target>.tar.xz` and `SHA256SUMS` from the
[prereleases](https://github.com/laputa-systems/git-build/releases), then
check just your asset and install the prefix anywhere:

```sh
awk '$2 == "git-2.98.0-aarch64-apple-darwin.tar.xz"' SHA256SUMS > CHECKSUM
shasum -a 256 -c CHECKSUM
mkdir -p ~/.local/lib/git
tar -xJf git-2.98.0-aarch64-apple-darwin.tar.xz -C ~/.local/lib/git
export PATH="$HOME/.local/lib/git/bin:$PATH"
```

Targets: `aarch64-apple-darwin`, `aarch64-unknown-linux-musl`,
`x86_64-unknown-linux-musl`. Each archive has a
`git-<version>-<target>.manifest.json` beside it with the schema version,
product, version, target, source revision, `sources.lock.json` digest,
upstream archive digest, dirty flag, toolchain, and `http_backend` path
relative to the prefix.


Interactive `git -v` and `git --version` show the maintainer footer.
Redirected version output and the `git version` command keep Git's
machine-readable output.
