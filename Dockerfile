# syntax=docker/dockerfile:1.18@sha256:dabfc0969b935b2080555ace70ee69a5261af8a8f1b4df97b9e7fbcf6722eddf

FROM scratch AS rustup-arm64
ADD --checksum=sha256:956deacdc27ab82ae7ac821d5d3e9e95e4795d476d17efe99743bb8531ca1031 \
    https://static.rust-lang.org/rustup/archive/1.29.3/aarch64-unknown-linux-musl/rustup-init /rustup-init

FROM scratch AS rustup-amd64
ADD --checksum=sha256:1552169aba2836777136ccff7a381e95c17233b5d8250cd5e10ae3cb971bfcfc \
    https://static.rust-lang.org/rustup/archive/1.29.3/x86_64-unknown-linux-musl/rustup-init /rustup-init

FROM rustup-${TARGETARCH} AS rustup

FROM ghcr.io/joshuarli/musl-toolchain@sha256:8a372c6a873b7613987fecc1102f68fb16f4fc4e607432adad924dc1506eae54 AS build

RUN apk add --no-cache linux-headers=7.0.0-r1

ARG RUST_CHANNEL
ARG RUST_TARGET
ENV CARGO_HOME=/opt/cargo RUSTUP_HOME=/opt/rustup
ENV PATH=/opt/cargo/bin:$PATH
RUN --mount=from=rustup,source=/rustup-init,target=/tmp/bootstrap \
    set -eu; \
    install -m 755 /tmp/bootstrap /tmp/rustup-init; \
    /tmp/rustup-init -y --no-modify-path --profile minimal --default-toolchain "$RUST_CHANNEL" \
        --target aarch64-unknown-linux-musl,x86_64-unknown-linux-musl; \
    rm /tmp/rustup-init

WORKDIR /src

ARG GIT_VERSION
ARG GIT_ARCHIVE_URL
ARG GIT_ARCHIVE_SHA256
ARG ZLIB_VERSION
ARG ZLIB_ARCHIVE_URL
ARG ZLIB_ARCHIVE_SHA256
RUN test -n "$GIT_VERSION" && test -n "$GIT_ARCHIVE_URL" && test -n "$GIT_ARCHIVE_SHA256" \
    && test -n "$ZLIB_VERSION" && test -n "$ZLIB_ARCHIVE_URL" && test -n "$ZLIB_ARCHIVE_SHA256"

# BuildKit fetches and unpacks the pinned release archives from sources.lock.json.
# Their SHA-256 keeps the sources immutable without putting a downloader or CA
# bundle in the image.
ADD --checksum=sha256:${ZLIB_ARCHIVE_SHA256} \
    --unpack=true \
    ${ZLIB_ARCHIVE_URL} /src/
ADD --checksum=sha256:${GIT_ARCHIVE_SHA256} \
    --unpack=true \
    ${GIT_ARCHIVE_URL} /src/

# Alpine's libz.a is built by GCC; build zlib with the builder's clang instead.
WORKDIR /src/zlib-${ZLIB_VERSION}
RUN set -eux; \
    CC=clang AR=llvm-ar RANLIB=llvm-ranlib CFLAGS="-O3 -fPIC -DNDEBUG" \
        ./configure --static --prefix=/opt/zlib; \
    make -j"$(getconf _NPROCESSORS_ONLN)" install

WORKDIR /src/git-${GIT_VERSION}

COPY --from=git-patches /owned-help.patch /tmp/owned-help.patch
COPY --from=git-patches /runtime-prefix-realpath.patch /tmp/runtime-prefix-realpath.patch
COPY --from=git-patches /worktree-cow.patch /tmp/worktree-cow.patch
RUN git apply /tmp/owned-help.patch /tmp/runtime-prefix-realpath.patch /tmp/worktree-cow.patch

# musl does not expose REG_STARTEND; use Git's compatibility regex. The
# builder's default clang config links its bundled libc.a; compile and link
# against the image's /usr/lib/libc.a instead and record the linker trace for
# the release workflow's static check.
RUN set -eux; \
    cc="clang --no-default-config -fuse-ld=lld --rtlib=compiler-rt --unwindlib=libunwind"; \
    mkdir /trace; \
    make -j"$(getconf _NPROCESSORS_ONLN)" \
        CC="$cc" \
        AR="$AR" \
        RANLIB="$RANLIB" \
        STRIP=llvm-strip \
        RUST_TARGETS="$RUST_TARGET" \
        CFLAGS="-O3 -flto -DNDEBUG -pipe -ffunction-sections -fdata-sections -fstack-protector-strong -I/opt/zlib/include" \
        LDFLAGS="-static-pie -flto -Wl,--gc-sections -Wl,--trace -L/opt/zlib/lib -L/opt/llvm-musl/lib" \
        NO_CURL=YesPlease \
        NO_EXPAT=YesPlease \
        NO_GETTEXT=YesPlease \
        NO_GITWEB=YesPlease \
        NO_OPENSSL=YesPlease \
        NO_PERL=YesPlease \
        NO_PYTHON=YesPlease \
        NO_REGEX=NeedsStartEnd \
        NO_TCLTK=YesPlease \
        RUNTIME_PREFIX=YesPlease \
        prefix=/usr \
        git \
        git-shell \
        scalar \
        git-submodule \
        git-sh-setup \
        git-sh-i18n \
        git-sh-i18n--envsubst \
        > /tmp/build.log 2>&1 || { tail -n 100 /tmp/build.log >&2; exit 1; }; \
    grep '^/' /tmp/build.log | LC_ALL=C sort -u > /trace/linker-trace; \
    test -s /trace/linker-trace; \
    ./git --version; \
    llvm-strip --strip-unneeded git git-shell scalar git-sh-i18n--envsubst; \
    mkdir -p /out/bin /out/libexec/git-core /out/share/git-core; \
    for program in git git-shell scalar; do \
        test -x "$program"; \
        install -m 755 "$program" "/out/bin/$program"; \
    done; \
    for helper in git-receive-pack git-upload-archive git-upload-pack; do \
        ln -s git "/out/bin/$helper"; \
    done; \
    for program in git-shell git-sh-i18n--envsubst git-submodule; do \
        test -x "$program"; \
        install -m 755 "$program" "/out/libexec/git-core/$program"; \
    done; \
    for lib in git-sh-setup git-sh-i18n; do \
        test -s "$lib"; \
        install -m 644 "$lib" "/out/libexec/git-core/$lib"; \
    done; \
    chmod 644 /out/libexec/git-core/git-sh-setup /out/libexec/git-core/git-sh-i18n; \
    for helper in git-upload-pack git-receive-pack git-upload-archive git-submodule--helper; do \
        ln -s git "/out/libexec/git-core/$helper"; \
    done; \
    ln -s ../../bin/git /out/libexec/git-core/git; \
    ln -s ../../bin/scalar /out/libexec/git-core/scalar; \
    make -C templates all >/dev/null; \
    mkdir -p /out/share/git-core/templates; \
    (cd templates/blt && tar cf - .) | (cd /out/share/git-core/templates && tar xf -); \
    rm -rf templates/blt templates/boilerplates.made; \
    for helper in git git-shell scalar; do \
        test -z "$(ldd "$helper" 2>&1 | grep -F '=>' || true)"; \
    done

COPY scripts/qualify-binaries.sh /tmp/qualify-binaries.sh

RUN sh /tmp/qualify-binaries.sh /out \
    && rm /tmp/qualify-binaries.sh

FROM alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6 AS runtime-test

ARG GIT_VERSION
ENV GIT_EXPECTED_VERSION=${GIT_VERSION}

COPY --from=build /out/ /opt/git-pkg/
COPY --chmod=755 test/runtime.sh /opt/git-runtime-test

RUN GIT_BIN_DIR=/opt/git-pkg/bin sh /opt/git-runtime-test \
    && rm /opt/git-runtime-test

FROM scratch AS artifacts

COPY --from=build /out/ /
COPY --from=build /trace/linker-trace /linker-trace
