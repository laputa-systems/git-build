#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
. "$script_dir/sha256.sh"
version=$(sh "$script_dir/source-lock.sh" git version)
archive_url=$(sh "$script_dir/source-lock.sh" git url)
archive_sha256=$(sh "$script_dir/source-lock.sh" git sha256)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd -P)
source_parent="$repo_root/src"
source_dir="$source_parent/git-$version"
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/git-minimal-source.XXXXXX")

trap 'rm -rf "$work_dir"' EXIT HUP INT TERM

archive="$work_dir/git-$version.tar.xz"
staged_dir="$work_dir/unpack/git-$version"

command -v curl >/dev/null
command -v tar >/dev/null
command -v awk >/dev/null

curl --fail --location --retry 3 --output "$archive" "$archive_url"
printf '%s  %s\n' "$archive_sha256" "$archive" | sha256 -c -
mkdir -p "$work_dir/unpack"
tar -xJf "$archive" -C "$work_dir/unpack"
test -f "$staged_dir/Makefile"
patch -d "$staged_dir" -p1 < "$repo_root/patches/owned-help.patch"
patch -d "$staged_dir" -p1 < "$repo_root/patches/runtime-prefix-realpath.patch"
patch -F 0 -d "$staged_dir" -p1 < "$repo_root/patches/worktree-cow.patch"
patch -F 0 -d "$staged_dir" -p1 < "$repo_root/patches/http-native-ca.patch"

# These headers are the only build metadata normally generated from the
# Documentation tree. Generate them while the complete release archive is
# still present, then keep the generated snapshots with the trimmed source.
mkdir -p "$staged_dir/.depend"
sh "$staged_dir/tools/generate-configlist.sh" \
    "$staged_dir" "$staged_dir/config-list.h" \
    "$staged_dir/.depend/config-list.h.d"
sh "$staged_dir/tools/generate-cmdlist.sh" \
    "$staged_dir" "$staged_dir/command-list.h"
sh "$staged_dir/tools/generate-hooklist.sh" \
    "$staged_dir" "$staged_dir/hook-list.h"

# The generated command and hook metadata is checked in below, so those
# Makefile rules must not try to revisit Documentation after it is removed.
awk '
    /^command-list\.h: tools\/generate-cmdlist\.sh/ {
        print "# command-list.h is a checked-in snapshot for this trimmed tree."
        print "command-list.h:"
        skip_command = 1
        next
    }
    skip_command && /^hook-list\.h:/ {
        skip_command = 0
    }
    skip_command { next }
    /^hook-list\.h: tools\/generate-hooklist\.sh/ {
        print "# hook-list.h is a checked-in snapshot for this trimmed tree."
        print "hook-list.h:"
        skip_hook = 1
        next
    }
    skip_hook && /^SCRIPT_DEFINES/ {
        skip_hook = 0
    }
    skip_hook { next }
    { print }
' "$staged_dir/Makefile" > "$work_dir/Makefile"
mv "$work_dir/Makefile" "$staged_dir/Makefile"

awk '
    /^## gitweb\/Makefile inclusion:/ {
        print "# gitweb is omitted from this trimmed tree."
        skip_gitweb = 1
        next
    }
    skip_gitweb && /^### Installation rules/ {
        skip_gitweb = 0
    }
    skip_gitweb { next }
    { print }
' "$staged_dir/Makefile" > "$work_dir/Makefile"
mv "$work_dir/Makefile" "$staged_dir/Makefile"

# Keep the C sources, Makefile, generator tools, and metadata needed by the
# selected production targets. Everything below is outside that build surface.
for path in \
    .cirrus.yml \
    .editorconfig \
    .github \
    .gitattributes \
    .gitignore \
    .gitmodules \
    .gitlab-ci.yml \
    .mailmap \
    .tsan-suppressions \
    ci \
    contrib \
    Documentation \
    git-gui \
    gitk-git \
    gitweb \
    mergetools \
    oss-fuzz \
    perl \
    po \
    RelNotes \
    subprojects \
    t; do
    rm -rf "$staged_dir/$path"
done

rm -rf "$staged_dir/.depend"

# git-remote-http needs remote-curl.c, http.c, http-walker.c and
# git-curl-compat.h; the HTTP server, dumb fetch and push programs are omitted.
rm -f \
    "$staged_dir/daemon.c" \
    "$staged_dir/http-backend.c" \
    "$staged_dir/http-fetch.c" \
    "$staged_dir/http-push.c" \
    "$staged_dir/imap-send.c"

for file in \
    "$staged_dir"/git-*.perl \
    "$staged_dir"/git-*.py \
    "$staged_dir"/git-*.sh; do
    test -e "$file" || continue
    case "$file" in
    "$staged_dir"/git-submodule.sh|\
    "$staged_dir"/git-sh-setup.sh|\
    "$staged_dir"/git-sh-i18n.sh)
        ;;
    *)
        rm -f "$file"
        ;;
    esac
done

rm -rf "$source_dir"
mkdir -p "$source_parent"
mv "$staged_dir" "$source_dir"

printf 'Wrote trimmed Git %s source to %s\n' "$version" "$source_dir"
