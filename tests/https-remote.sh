#!/bin/sh
set -eu

# HTTPS transport qualification for a packaged prefix.
#
# Offline, against a loopback listener that records the first byte of each
# connection: the default configuration starts a TLS handshake with the
# platform verifier, and a configured CA file or directory that cannot be
# loaded fails before any handshake byte is sent.
#
# Online, against public GitHub (no credentials): clone
# https://github.com/laputa-systems/git-build.git, then require certificate
# rejection when http.sslCAInfo names an unrelated root and pin rejection when
# http.pinnedPubkey names a different key.
#
# Usage: sh tests/https-remote.sh <prefix_dir>

if [ "$#" -ne 1 ]; then
    echo "usage: sh tests/https-remote.sh <prefix_dir>" >&2
    exit 1
fi

prefix_dir=$(CDPATH='' cd -- "$1" && pwd -P)
git="$prefix_dir/bin/git"
exec_dir="$prefix_dir/libexec/git-core"
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
remote=https://github.com/laputa-systems/git-build.git
# tests/fixtures/unrelated-root.pem is the CPython test CA (CN=our-ca-server),
# copied from laputa-systems/python-build@fdb0989
# backend/vendor/rtls/tests/certdata/pycacert.pem. It signs nothing GitHub serves.
unrelated_root="$script_dir/fixtures/unrelated-root.pem"

fail() {
    echo "https-remote: $1" >&2
    if [ -s "$work/err" ]; then
        sed 's/^/  stderr: /' "$work/err" >&2
    fi
    exit 1
}

work=$(mktemp -d "${TMPDIR:-/tmp}/git-https.XXXXXX")
work=$(CDPATH='' cd -- "$work" && pwd -P)
listener_pid=
cleanup() {
    if [ -n "$listener_pid" ]; then
        kill "$listener_pid" 2>/dev/null || true
        wait "$listener_pid" 2>/dev/null || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

mkdir -p "$work/home/.config" "$work/empty-ca-dir"
# Run outside any repository so the caller's checkout cannot affect discovery.
cd "$work"
export HOME="$work/home"
export XDG_CONFIG_HOME="$work/home/.config"
export GIT_CONFIG_NOSYSTEM=1
export GIT_TERMINAL_PROMPT=0
unset GIT_SSL_CAINFO GIT_SSL_CAPATH GIT_SSL_NO_VERIFY GIT_SSL_CERT GIT_SSL_KEY \
    GIT_SSL_VERSION GIT_SSL_CIPHER_LIST GIT_PROXY_SSL_CAINFO \
    HTTPS_PROXY https_proxy ALL_PROXY all_proxy

test -x "$exec_dir/git-remote-http" || fail "$exec_dir/git-remote-http is missing"
test ! -L "$exec_dir/git-remote-http" || fail "git-remote-http must be an executable, not a symlink"
test -L "$exec_dir/git-remote-https" || fail "git-remote-https must be a symlink"
https_target=$(readlink "$exec_dir/git-remote-https")
test "$https_target" = git-remote-http || fail "git-remote-https links to $https_target, want git-remote-http"

# Runs git and expects failure; stderr is left in $work/err.
expect_failure() {
    label=$1
    shift
    if "$git" "$@" >"$work/out" 2>"$work/err"; then
        fail "$label unexpectedly succeeded"
    fi
    if grep -q "remote helper" "$work/err"; then
        fail "$label could not find the HTTPS remote helper"
    fi
}

connections=0
# Waits for connection number $1 and prints the first byte the listener saw.
listener_byte() {
    want=$1
    tries=0
    while :; do
        count=0
        if [ -f "$work/listener.log" ]; then
            count=$(wc -l < "$work/listener.log")
            count=$((count + 0))
        fi
        if [ "$count" -ge "$want" ]; then
            break
        fi
        tries=$((tries + 1))
        if [ "$tries" -gt 20 ]; then
            fail "listener recorded $count connections, want $want"
        fi
        sleep 1
    done
    sed -n "${want}p" "$work/listener.log"
}

python3 -I "$script_dir/tls-listener.py" "$work/port" "$work/listener.log" &
listener_pid=$!
tries=0
while [ ! -s "$work/port" ]; do
    tries=$((tries + 1))
    if [ "$tries" -gt 20 ]; then
        fail "loopback listener did not start"
    fi
    sleep 1
done
port=$(cat "$work/port")
local_url="https://127.0.0.1:$port/fixture.git"

expect_failure "default trust" ls-remote "$local_url"
connections=$((connections + 1))
byte=$(listener_byte "$connections")
test "$byte" = 16 || fail "default trust sent first byte '$byte', want a TLS handshake record (16)"

expect_failure "missing CA file" -c "http.sslCAInfo=$work/missing.pem" ls-remote "$local_url"
connections=$((connections + 1))
byte=$(listener_byte "$connections")
test "$byte" = eof || fail "a missing CA file still sent '$byte'; it must fail before the handshake"

expect_failure "empty CA directory" -c "http.sslCAPath=$work/empty-ca-dir" ls-remote "$local_url"
connections=$((connections + 1))
byte=$(listener_byte "$connections")
test "$byte" = eof || fail "an empty CA directory still sent '$byte'; it must fail before the handshake"

kill "$listener_pid" 2>/dev/null || true
wait "$listener_pid" 2>/dev/null || true
listener_pid=

clone="$work/clone"
if ! "$git" clone --quiet --depth 1 "$remote" "$clone" 2>"$work/err"; then
    fail "clone of $remote failed"
fi
"$git" -C "$clone" rev-parse --verify HEAD >/dev/null || fail "clone of $remote has no HEAD"
"$git" -C "$clone" fsck --no-progress >/dev/null 2>"$work/err" || fail "clone of $remote fails fsck"
test -f "$clone/sources.lock.json" || fail "clone of $remote did not check out its files"
if ! "$git" -C "$clone" fetch --quiet --depth 1 origin 2>"$work/err"; then
    fail "fetch from $remote failed"
fi

expect_failure "unrelated CA file" -c "http.sslCAInfo=$unrelated_root" ls-remote "$remote"
grep -qi "certificate" "$work/err" || fail "unrelated CA file did not fail certificate verification"

wrong_pin="sha256//AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
expect_failure "wrong pinned key" -c "http.pinnedPubkey=$wrong_pin" ls-remote "$remote"
grep -qi "pinned" "$work/err" || fail "a wrong http.pinnedPubkey did not fail pinning"

printf 'HTTPS transport verified for %s\n' "$prefix_dir"
