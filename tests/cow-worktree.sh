#!/bin/sh
set -eu

if [ "$#" -ne 2 ] || [ -z "$2" ]; then
    echo "usage: sh tests/cow-worktree.sh <git-binary> <apfs-or-xfs-test-root>" >&2
    exit 2
fi

script_path=$0
case "$script_path" in /*) ;; *) script_path=$PWD/$script_path ;; esac
test_dir=$(CDPATH='' cd "${script_path%/*}" && pwd -P)
git_bin=$(command -v "$1")
case "$git_bin" in /*) ;; *) git_bin=$PWD/$git_bin ;; esac
git_bin=$(CDPATH='' cd "${git_bin%/*}" && pwd -P)/${git_bin##*/}
volume=$2
case "$volume" in /*) ;; *) volume=$PWD/$volume ;; esac
work_dir=$(mktemp -d "$volume/git-cow.XXXXXX")

cleanup() {
    rm -rf "$work_dir"
}

interrupt() {
    trap '' HUP INT TERM
    trap - EXIT
    cleanup
    trap - "$1"
    kill -s "$1" "$$"
}

trap cleanup EXIT
trap 'interrupt HUP' HUP
trap 'interrupt INT' INT
trap 'interrupt TERM' TERM
work_dir=$(CDPATH='' cd "$work_dir" && pwd -P)

cc "$test_dir/cow-probe.c" -o "$work_dir/probe"
cc "$test_dir/cow-blocks.c" -o "$work_dir/cow-blocks"
dd if=/dev/urandom of="$work_dir/probe-input" bs=4096 count=4 2>/dev/null
"$work_dir/probe" "$work_dir/probe-input" "$work_dir/probe-output"
cmp "$work_dir/probe-input" "$work_dir/probe-output"

case "$(uname -s)" in
    Darwin) cc -dynamiclib "$test_dir/cow-fault.c" -o "$work_dir/fault.dylib" ;;
    Linux) cc "$test_dir/cow-fault.c" -o "$work_dir/fault" ;;
esac

python3 -I "$test_dir/cow-worktree.py" "$git_bin" "$work_dir"
