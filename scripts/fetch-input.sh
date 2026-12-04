#!/bin/sh
set -eu

# Download one archive named in sources.lock.json into <dest-dir> and verify
# its SHA-256. A verified file already in place is kept.
# Usage: sh scripts/fetch-input.sh <input> <dest-dir>

if [ "$#" -ne 2 ]; then
    echo "usage: sh scripts/fetch-input.sh <input> <dest-dir>" >&2
    exit 1
fi

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
. "$script_dir/sha256.sh"
url=$(sh "$script_dir/source-lock.sh" "$1" url)
want=$(sh "$script_dir/source-lock.sh" "$1" sha256)
dest_dir=$2
file="$dest_dir/${url##*/}"

mkdir -p "$dest_dir"
if [ -f "$file" ] && printf '%s  %s\n' "$want" "$file" | sha256 -c - >/dev/null 2>&1; then
    printf '%s\n' "$file"
    exit 0
fi
partial=$(mktemp "$dest_dir/.fetch.XXXXXX")
trap 'rm -f "$partial"' EXIT
trap 'exit 1' HUP INT TERM
curl --fail --location --retry 3 --silent --show-error --output "$partial" "$url"
printf '%s  %s\n' "$want" "$partial" | sha256 -c - >/dev/null \
    || { echo "fetch-input: $url does not match sources.lock.json" >&2; exit 1; }
mv "$partial" "$file"
printf '%s\n' "$file"
