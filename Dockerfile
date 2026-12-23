# syntax=docker/dockerfile:1.18@sha256:dabfc0969b935b2080555ace70ee69a5261af8a8f1b4df97b9e7fbcf6722eddf

FROM ghcr.io/joshuarli/musl-toolchain@sha256:c0219cb1f54adf5f28879ca646b21363ef2a0aefcd0b5d08654712ef061454c6 AS build
ADD --checksum=sha256:720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd https://mirror.17166969.xyz/current/alpine/keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub

RUN apk add --no-cache --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community linux-headers=7.0.0-r1 patch=2.8.1-r0

ARG RUST_CHANNEL
ARG RUST_TARGET
ENV RUSTUP_TOOLCHAIN=${RUST_CHANNEL} RUSTUP_AUTO_INSTALL=0
RUN test -n "$RUST_CHANNEL" && rustup which cargo

# The fleet CPU floor for the build architecture, the one place the Linux build
# names CPU flags: every C compile below adds CPU_CFLAGS and every Rust compile
# adds CPU_RUSTFLAGS through /etc/cpu-floor.env.
RUN case "$(uname -m)" in \
        x86_64) cflags='-march=x86-64-v3 -madx -maes -mpclmul'; \
            rustflags='-C target-cpu=x86-64-v3 -C target-feature=+adx,+aes,+pclmulqdq' ;; \
        aarch64) cflags='-march=armv8-a+crypto'; rustflags='-C target-feature=+aes,+sha2' ;; \
        *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    printf "CPU_CFLAGS='%s'\nCPU_RUSTFLAGS='%s'\n" "$cflags" "$rustflags" > /etc/cpu-floor.env

WORKDIR /src

ARG GIT_VERSION
ARG GIT_ARCHIVE_URL
ARG GIT_ARCHIVE_SHA256
ARG ZLIB_VERSION
ARG ZLIB_ARCHIVE_URL
ARG ZLIB_ARCHIVE_SHA256
ARG RUSTLS_FFI_URL
ARG RUSTLS_FFI_SHA256
ARG CURL_ARCHIVE_URL
ARG CURL_ARCHIVE_SHA256
ARG XSH_URL
ARG XSH_SHA256
ARG BUILDLIB_XSH_URL
ARG BUILDLIB_XSH_SHA256
ARG BUILDLIB_C_BUILD_SHA256
RUN test -n "$GIT_VERSION" && test -n "$GIT_ARCHIVE_URL" && test -n "$GIT_ARCHIVE_SHA256" \
    && test -n "$ZLIB_VERSION" && test -n "$ZLIB_ARCHIVE_URL" && test -n "$ZLIB_ARCHIVE_SHA256" \
    && test -n "$RUSTLS_FFI_URL" && test -n "$RUSTLS_FFI_SHA256" \
    && test -n "$CURL_ARCHIVE_URL" && test -n "$CURL_ARCHIVE_SHA256" \
    && test -n "$XSH_URL" && test -n "$XSH_SHA256" \
    && test -n "$BUILDLIB_XSH_URL" && test -n "$BUILDLIB_XSH_SHA256" \
    && test -n "$BUILDLIB_C_BUILD_SHA256"

# The static zlib and libcurl archives are built by Buildlib's typed C build
# module under the pinned XSH runtime.
ADD --checksum=sha256:${XSH_SHA256} ${XSH_URL} /opt/xsh/xsh
ADD --checksum=sha256:${BUILDLIB_XSH_SHA256} ${BUILDLIB_XSH_URL} /opt/vmlib/buildlib-xsh.zip
RUN set -eux; \
    chmod 0755 /opt/xsh/xsh; \
    mkdir -p /opt/vmlib; \
    unzip -p /opt/vmlib/buildlib-xsh.zip c_build.xsh > /opt/vmlib/c_build.xsh; \
    printf '%s  %s\n' "$BUILDLIB_C_BUILD_SHA256" /opt/vmlib/c_build.xsh | busybox sha256sum -c -; \
    rm /opt/vmlib/buildlib-xsh.zip; \
    /opt/xsh/xsh --version
ENV PATH=/opt/xsh:$PATH XSH_MODULE_PATH=/opt/vmlib

# BuildKit fetches and unpacks the pinned release archives from sources.lock.json.
# Their SHA-256 keeps the sources immutable without putting a downloader or CA
# bundle in the image.
ADD --checksum=sha256:${ZLIB_ARCHIVE_SHA256} \
    --unpack=true \
    ${ZLIB_ARCHIVE_URL} /src/
ADD --checksum=sha256:${GIT_ARCHIVE_SHA256} \
    --unpack=true \
    ${GIT_ARCHIVE_URL} /src/

COPY scripts/build-c-libs.xsh /tls/scripts/

# Alpine's libz.a is built by GCC; build zlib with the builder's clang and the
# typed C build module instead.
WORKDIR /src/zlib-${ZLIB_VERSION}
RUN set -eux; \
    . /etc/cpu-floor.env; \
    CC=clang CFLAGS="-O3 -fPIC -DNDEBUG $CPU_CFLAGS" \
        xsh /tls/scripts/build-c-libs.xsh zlib "$RUST_TARGET" /src/zlib-${ZLIB_VERSION} /opt/zlib

# git-remote-http links a static libcurl whose TLS backend is rustls-ffi with
# the laputa-systems/graviola provider. Cargo fetches the locked crates and
# the pinned Graviola fork revision; scripts/check-rustls-graph.sh rejects any
# other crypto provider or OpenSSL binding.
ADD --checksum=sha256:${RUSTLS_FFI_SHA256} ${RUSTLS_FFI_URL} /src/rustls-ffi.crate
ADD --checksum=sha256:${CURL_ARCHIVE_SHA256} ${CURL_ARCHIVE_URL} /src/curl.tar.xz
COPY --from=git-patches /rustls-ffi/ /tls/patches/rustls-ffi/
COPY --from=git-patches /curl/ /tls/patches/curl/
COPY scripts/build-tls.sh scripts/check-rustls-graph.sh /tls/scripts/
RUN set -eu; \
    . /etc/cpu-floor.env; \
    CC="clang --no-default-config -fuse-ld=lld --rtlib=compiler-rt --unwindlib=libunwind" \
    CPPFLAGS="-I/opt/zlib/include" \
    CFLAGS="-O2 -pipe -fstack-protector-strong $CPU_CFLAGS" \
    RUSTFLAGS="$CPU_RUSTFLAGS" \
    LDFLAGS="-L/opt/zlib/lib -L/opt/llvm-musl/lib" \
    sh /tls/scripts/build-tls.sh "$RUST_TARGET" /src/rustls-ffi.crate /src/curl.tar.xz /tmp/tls /opt/tls

WORKDIR /src/git-${GIT_VERSION}

COPY --from=git-patches /owned-help.patch /tmp/owned-help.patch
COPY --from=git-patches /runtime-prefix-realpath.patch /tmp/runtime-prefix-realpath.patch
COPY --from=git-patches /worktree-cow.patch /tmp/worktree-cow.patch
COPY --from=git-patches /http-native-ca.patch /tmp/http-native-ca.patch
RUN git apply /tmp/owned-help.patch /tmp/runtime-prefix-realpath.patch /tmp/worktree-cow.patch \
    /tmp/http-native-ca.patch

# musl does not expose REG_STARTEND; use Git's compatibility regex. The
# builder's default clang config links its bundled libc.a; compile and link
# against the image's /usr/lib/libc.a instead and record the linker trace for
# the release workflow's static check.
RUN set -eux; \
    . /etc/cpu-floor.env; \
    export RUSTFLAGS="$CPU_RUSTFLAGS"; \
    cc="clang --no-default-config -fuse-ld=lld --rtlib=compiler-rt --unwindlib=libunwind"; \
    mkdir /trace; \
    curl_libs="$(sh /opt/tls/bin/curl-config --static-libs)"; \
    make -j"$(getconf _NPROCESSORS_ONLN)" \
        CC="$cc" \
        AR="$AR" \
        RANLIB="$RANLIB" \
        STRIP=llvm-strip \
        RUST_TARGETS="$RUST_TARGET" \
        CFLAGS="-O3 -flto -DNDEBUG -pipe -ffunction-sections -fdata-sections -fstack-protector-strong $CPU_CFLAGS -I/opt/zlib/include" \
        LDFLAGS="-static-pie -flto -Wl,--gc-sections -Wl,--trace -L/opt/zlib/lib -L/opt/llvm-musl/lib" \
        CURL_CFLAGS="-I/opt/tls/include" \
        CURL_LDFLAGS="$curl_libs" \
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
        git-remote-http \
        git-http-backend \
        git-merge-octopus \
        git-merge-resolve \
        git-merge-one-file \
        > /tmp/build.log 2>&1 || { tail -n 100 /tmp/build.log >&2; exit 1; }; \
    grep '^/' /tmp/build.log | LC_ALL=C sort -u > /trace/linker-trace; \
    test -s /trace/linker-trace; \
    ./git --version; \
    llvm-strip --strip-unneeded git git-shell scalar git-sh-i18n--envsubst git-remote-http git-http-backend; \
    mkdir -p /out/bin /out/libexec/git-core /out/share/git-core; \
    for program in git git-shell scalar; do \
        test -x "$program"; \
        install -m 755 "$program" "/out/bin/$program"; \
    done; \
    for helper in git-receive-pack git-upload-archive git-upload-pack; do \
        ln -s git "/out/bin/$helper"; \
    done; \
    for program in git-shell git-sh-i18n--envsubst git-submodule git-remote-http git-http-backend git-merge-octopus git-merge-resolve git-merge-one-file; do \
        test -x "$program"; \
        install -m 755 "$program" "/out/libexec/git-core/$program"; \
    done; \
    ln -s git-remote-http /out/libexec/git-core/git-remote-https; \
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
    for helper in git git-shell scalar git-remote-http git-http-backend; do \
        test -z "$(ldd "$helper" 2>&1 | grep -F '=>' || true)"; \
    done

COPY scripts/qualify-binaries.sh /tmp/qualify-binaries.sh

RUN sh /tmp/qualify-binaries.sh /out \
    && rm /tmp/qualify-binaries.sh

FROM scratch AS artifacts

COPY --from=build /out/ /
COPY --from=build /trace/linker-trace /linker-trace
