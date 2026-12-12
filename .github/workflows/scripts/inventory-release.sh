#!/bin/sh
set -eu

assets_dir=$1
revision=$2
. scripts/sha256.sh
version=$(sh scripts/source-lock.sh git version)
lock_digest=$(sha256 sources.lock.json)
lock_sha256=${lock_digest%% *}

expected=$(
    for target in aarch64-apple-darwin aarch64-unknown-linux-musl x86_64-unknown-linux-musl; do
        asset="git-$version-$target"
        jaq -e \
            --arg version "$version" \
            --arg target "$target" \
            --arg revision "$revision" \
            --arg lock "$lock_sha256" \
            ".schema_version == 1 and .product == \"git\" and .version == \$version
                and .target == \$target and .source_revision == \$revision
                and .sources_lock_sha256 == \$lock
                and .http_backend == \"libexec/git-core/git-http-backend\"" \
            "$assets_dir/$asset.manifest.json" >/dev/null || {
            printf 'invalid release manifest: %s\n' "$assets_dir/$asset.manifest.json" >&2
            exit 1
        }
        test -f "$assets_dir/$asset.tar.xz" || {
            printf 'missing release archive: %s\n' "$assets_dir/$asset.tar.xz" >&2
            exit 1
        }
        printf '%s\n' "$asset.manifest.json" "$asset.tar.xz"
    done
)
actual=$(cd "$assets_dir" && printf '%s\n' git-*.tar.xz git-*.manifest.json | LC_ALL=C sort)
if [ "$actual" != "$expected" ]; then
    printf 'missing, duplicate, or extra release assets:\n%s\n' "$actual" >&2
    exit 1
fi
