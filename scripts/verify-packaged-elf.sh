#!/bin/sh
set -eu

if [ "$#" -ne 5 ]; then
    echo "usage: sh scripts/verify-packaged-elf.sh <archive> <extracted-prefix> <linux-triple> <verifier> <linker-trace>" >&2
    exit 1
fi

archive=$1
prefix=$2
case "$3" in
    aarch64-unknown-linux-musl) machine=aarch64 ;;
    x86_64-unknown-linux-musl) machine=x86_64 ;;
    *) echo "verify-packaged-elf: unsupported target $3" >&2; exit 1 ;;
esac
verifier=$4
trace=$5
if [ ! -f "$trace" ] || [ -L "$trace" ] || [ ! -s "$trace" ]; then
    echo "verify-packaged-elf: missing or invalid linker trace for $3: $trace" >&2
    exit 1
fi

. "$(dirname -- "$0")/sha256.sh"
member_copy=$(mktemp "${TMPDIR:-/tmp}/git-release-elf.XXXXXX")
trap 'rm -f "$member_copy"' EXIT HUP INT TERM

for member in bin/git bin/git-shell bin/scalar \
    libexec/git-core/git-shell libexec/git-core/git-sh-i18n--envsubst \
    libexec/git-core/git-remote-http; do
    tar -xJOf "$archive" -- "$member" > "$member_copy"
    checksum=$(sha256 < "$member_copy")
    python3 "$verifier" --trace "$trace" --machine "$machine" --sha256 "${checksum%% *}" "$prefix/$member"
done
