#!/bin/sh
set -eu

# Build the static TLS stack behind git-remote-http: rustls-ffi with the
# laputa-systems/graviola crypto provider, then libcurl with the Rustls
# backend and only the HTTP and HTTPS protocols. No OpenSSL, ring or AWS-LC
# enters the dependency graph.
#
# Usage: sh scripts/build-tls.sh <rust-target> <rustls-ffi.crate> \
#            <curl.tar.xz> <work-dir> <prefix>
#
# The caller passes the C toolchain through CC, CPPFLAGS, CFLAGS, LDFLAGS,
# AR and RANLIB, and selects the Rust toolchain with RUSTUP_TOOLCHAIN.
# The prefix receives lib/librustls.a, lib/libcurl.a, include/ and
# bin/curl-config; link Git's remote helper with `curl-config --static-libs`.

if [ "$#" -ne 5 ]; then
    echo "usage: sh scripts/build-tls.sh <rust-target> <rustls-ffi.crate> <curl.tar.xz> <work-dir> <prefix>" >&2
    exit 1
fi

target=$1
crate=$2
curl_archive=$3
work_dir=$4
prefix=$5

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
patch_dir=$(CDPATH='' cd -- "$script_dir/../patches" && pwd -P)

fail() {
    echo "build-tls: $1" >&2
    exit 1
}

test -f "$crate" || fail "$crate is missing"
test -f "$curl_archive" || fail "$curl_archive is missing"
command -v cargo >/dev/null || fail "cargo is required"
command -v patch >/dev/null || fail "patch is required"
command -v xsh >/dev/null || fail "xsh is required"

rm -rf "$work_dir" "$prefix"
mkdir -p "$work_dir/rustls-ffi" "$work_dir/curl" "$prefix/lib" "$prefix/include"
work_dir=$(CDPATH='' cd -- "$work_dir" && pwd -P)
prefix=$(CDPATH='' cd -- "$prefix" && pwd -P)
jobs=$(getconf _NPROCESSORS_ONLN)

# rustls-ffi, with Graviola as its only crypto provider.
rustls_source="$work_dir/rustls-ffi"
tar -xzf "$crate" -C "$rustls_source" --strip-components=1
test "$(sed -n 's/^name = "\(.*\)"$/\1/p' "$rustls_source/Cargo.toml" | sed -n 1p)" = rustls-ffi \
    || fail "$crate is not the rustls-ffi crate"
patch --batch -s -p1 -d "$rustls_source" -i "$patch_dir/rustls-ffi/0001-graviola-provider.patch"

sh "$script_dir/check-rustls-graph.sh" "$rustls_source" "$target"

if ! (
    cd "$rustls_source"
    RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }--print native-static-libs" \
        cargo build --locked --release --no-default-features --features graviola \
        --target "$target" --lib
) > "$work_dir/rustls-build.log" 2>&1; then
    tail -n 100 "$work_dir/rustls-build.log" >&2
    fail "rustls-ffi build failed"
fi
native_libs=$(sed -n 's/^.*native-static-libs: //p' "$work_dir/rustls-build.log" | tail -n 1)
test -n "$native_libs" || fail "rustc did not report rustls-ffi's native link libraries"
install -m 644 "$rustls_source/target/$target/release/librustls_ffi.a" "$prefix/lib/librustls.a"
cat "$rustls_source/src/rustls.h" "$rustls_source/src/rustls_graviola.h" > "$prefix/include/rustls.h"

# libcurl with the Rustls backend. The laputa-systems/curl patches add
# CURLOPT_CAPATH and CURLOPT_PINNEDPUBLICKEY to that backend, which Git's
# http.sslCAPath and http.pinnedPubkey rely on.
curl_source="$work_dir/curl"
tar -xJf "$curl_archive" -C "$curl_source" --strip-components=1
for curl_patch in "$patch_dir"/curl/*.patch; do
    patch --batch -s -p1 -d "$curl_source" -i "$curl_patch"
done

# There is no compiled-in CA bundle or directory: Git selects the platform
# verifier when no CA file or directory is configured (patches/http-native-ca.patch).
if ! (
    cd "$curl_source"
    ./configure \
        --prefix="$prefix" \
        --disable-shared --enable-static \
        --with-rustls="$prefix" \
        --with-zlib \
        --without-ca-bundle --without-ca-path --without-ca-fallback --disable-ca-native \
        --without-libpsl --without-libidn2 --without-nghttp2 --without-brotli --without-zstd \
        --without-libssh2 --without-apple-idn \
        --disable-ldap --disable-ldaps --disable-dict --disable-file --disable-ftp \
        --disable-gopher --disable-imap --disable-ipfs --disable-mqtt --disable-pop3 \
        --disable-rtsp --disable-smb --disable-smtp --disable-telnet --disable-tftp \
        --disable-websockets --disable-ntlm --disable-manual --disable-docs \
        LIBS="$native_libs"
) > "$work_dir/curl-configure.log" 2>&1; then
    tail -n 100 "$work_dir/curl-configure.log" >&2
    tail -n 100 "$curl_source/config.log" >&2
    fail "curl configure failed"
fi
# configure writes lib/curl_config.h, curl-config and the compiler flags; the
# typed C build module compiles and installs the static archive.
if ! (
    cd "$curl_source"
    xsh "$script_dir/build-c-libs.xsh" curl "$target" "$curl_source" "$prefix"
) > "$work_dir/curl-build.log" 2>&1; then
    tail -n 100 "$work_dir/curl-build.log" >&2
    fail "curl build failed"
fi

curl_config="$prefix/bin/curl-config"
test "$(sh "$curl_config" --ssl-backends)" = Rustls || fail "libcurl does not use the Rustls backend"
protocols=$(sh "$curl_config" --protocols | tr '\n' ' ')
test "$protocols" = "HTTP HTTPS " || fail "libcurl protocols are '$protocols', want HTTP HTTPS"
test -s "$prefix/lib/libcurl.a" || fail "libcurl.a is missing"
test ! -e "$prefix/lib/libcurl.so" || fail "libcurl must be static only"
test ! -e "$prefix/lib/libcurl.dylib" || fail "libcurl must be static only"

printf 'Built static libcurl %s with rustls-ffi and Graviola for %s in %s\n' \
    "$(sh "$curl_config" --version)" "$target" "$prefix"
