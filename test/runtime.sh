#!/bin/sh
set -eu

bin_dir=${GIT_BIN_DIR:-/usr/local/bin}
bin_dir=$(CDPATH= cd -- "$bin_dir" && pwd -P)
git="$bin_dir/git"
prefix_dir=$(dirname "$bin_dir")
exec_dir="$prefix_dir/libexec/git-core"
script_path=$0
case "$script_path" in /*) ;; *) script_path=$PWD/$script_path ;; esac
script_dir=$(CDPATH='' cd "${script_path%/*}" && pwd -P)
if [ -n "${GIT_EXPECTED_VERSION:-}" ]; then
    expected_version=$GIT_EXPECTED_VERSION
else
    expected_version=$(sh "$script_dir/../scripts/source-lock.sh" git version)
fi

test -x "$git"
test -n "$expected_version"
test "$("$git" --version)" = "git version $expected_version"

exec_path=$("$git" --exec-path)
if [ -n "${GIT_EXPECTED_EXEC_PATH:-}" ]; then
    want=$(CDPATH= cd -- "$(dirname "$GIT_EXPECTED_EXEC_PATH")" && pwd -P)/$(basename "$GIT_EXPECTED_EXEC_PATH")
    got=$(CDPATH= cd -- "$exec_path" 2>/dev/null && pwd -P || printf '%s' "$exec_path")
    test "$got" = "$want" || {
        echo "exec-path $exec_path, want $want" >&2
        exit 1
    }
else
    case "$exec_path" in
        /*) ;;
        *) echo "exec-path $exec_path is not absolute" >&2; exit 1 ;;
    esac
    case "$exec_path" in
        "$bin_dir"/*) echo "exec-path $exec_path tracks $bin_dir, want relocatable" >&2; exit 1 ;;
    esac
    case "$exec_path" in
        */libexec/git-core) ;;
        *) echo "exec-path $exec_path is not <prefix>/libexec/git-core" >&2; exit 1 ;;
    esac
fi

check_linkage() {
    case "$(uname -s)" in
        Linux)
            test -z "$(ldd "$1" 2>&1 | grep -F '=>' || true)"
            ;;
        Darwin)
            test -z "$(otool -L "$1" | sed '1d' | awk '$1 !~ /^\/(usr\/lib|System\/Library)\// { print $1 }')"
            ;;
        *)
            echo "unsupported runtime: $(uname -s)" >&2
            exit 1
            ;;
    esac
}

check_linkage "$git"
check_linkage "$bin_dir/git-shell"
check_linkage "$bin_dir/scalar"
check_linkage "$exec_dir/git-sh-i18n--envsubst"
check_linkage "$exec_dir/git-remote-http"

test -x "$bin_dir/git-shell"
test ! -L "$bin_dir/git-shell"
test -x "$bin_dir/scalar"
test ! -L "$bin_dir/scalar"
for helper in git-upload-archive git-upload-pack git-receive-pack; do
    test -x "$bin_dir/$helper"
    test -L "$bin_dir/$helper"
done

test -x "$exec_dir/git-shell"
test ! -L "$exec_dir/git-shell"
for helper in git-upload-archive git-upload-pack git-receive-pack git-submodule--helper; do
    test -x "$exec_dir/$helper"
    test -L "$exec_dir/$helper"
done
for program in git scalar; do
    test -L "$exec_dir/$program"
done
test -x "$exec_dir/git-submodule"
test ! -L "$exec_dir/git-submodule"
test -s "$exec_dir/git-sh-setup"
test -s "$exec_dir/git-sh-i18n"
test -x "$exec_dir/git-sh-i18n--envsubst"
test ! -L "$exec_dir/git-sh-i18n--envsubst"
test -d "$prefix_dir/share/git-core/templates/hooks"

for omitted in git-cvsserver git-lfs git-filter-repo git-remote-ftp git-remote-ftps git-http-push; do
    test ! -e "$bin_dir/$omitted"
    test ! -e "$exec_dir/$omitted"
done

if [ -n "${GIT_QUALIFY_SCRIPT:-}" ]; then
    sh "$GIT_QUALIFY_SCRIPT" "$prefix_dir"
fi

test_home=$(mktemp -d "${TMPDIR:-/tmp}/git-runtime.XXXXXX")
trap 'rm -rf "$test_home"' EXIT HUP INT TERM
export HOME="$test_home"
export XDG_CONFIG_HOME="$test_home/.config"
export PATH="$bin_dir:$PATH"

python3 -I "$script_dir/../tests/http-backend.py" "$git" "$test_home/smart-http"
check_linkage "$exec_dir/git-http-backend"

# Templates ship under share/git-core/templates; a plain `git init` must find
# them through RUNTIME_PREFIX without --template= and copy the sample hooks.
template_repo="$test_home/template-repo"
mkdir "$template_repo"
(
    cd "$template_repo"
    git init -q >"$test_home/init.out" 2>"$test_home/init.err"
)
if grep -q "templates not found" "$test_home/init.err"; then
    echo "git init could not find the packaged templates" >&2
    cat "$test_home/init.err" >&2
    exit 1
fi
test -n "$(find "$template_repo/.git/hooks" -name '*.sample' | head -n 1)" || {
    echo "git init did not populate hooks from the templates" >&2
    exit 1
}
cat > "$test_home/footer" <<'EOF'
Maintained by Joshua Li: https://github.com/laputa-systems/git-build
Bugs and features: docs/roadmap.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
EOF
for flag in -h --help; do
    "$git" "$flag" > "$test_home/help" 2> "$test_home/help.err"
    test ! -s "$test_home/help.err"
    tail -n 6 "$test_home/help" > "$test_home/help-footer"
    cmp "$test_home/footer" "$test_home/help-footer"
    test "$(grep -c -F 'Maintained by Joshua Li:' "$test_home/help")" = 1
done
python3 -I "$script_dir/../tests/owned-version.py" "$git" "$expected_version" "$test_home/footer"
for output in commands completion; do
    case "$output" in
        commands) "$git" --list-cmds=main > "$test_home/$output" ;;
        completion) "$git" help --config-for-completion > "$test_home/$output" ;;
    esac
    if grep -q -F 'Maintained by Joshua Li:' "$test_home/$output"; then
        echo "footer appeared in $output output" >&2
        exit 1
    fi
done
mkdir -p "$XDG_CONFIG_HOME/git"
: > "$XDG_CONFIG_HOME/git/config"

sh "$script_dir/../tests/https-remote.sh" "$prefix_dir"

git config --global user.name "Joshua Li"
git config --global user.email joshuarli98@gmail.com
test "$(git config --global --get user.name)" = "Joshua Li"
test "$(git config --global --get user.email)" = joshuarli98@gmail.com
test -f "$XDG_CONFIG_HOME/git/config"

repo="$test_home/repo"
mkdir "$repo"
repo=$(cd "$repo" && pwd -P)
cd "$repo"
git init -q --template=
printf '%s\n' hello > hello.txt
git add hello.txt
GIT_AUTHOR_NAME=Joshua \
GIT_AUTHOR_EMAIL=joshua@example.com \
GIT_COMMITTER_NAME=Joshua \
GIT_COMMITTER_EMAIL=joshua@example.com \
    git commit -qm initial

branch=$(git branch --show-current)
test -n "$branch"
git rev-parse --is-inside-work-tree
test "$(git rev-parse --show-toplevel)" = "$repo"
git show-ref --verify --quiet "refs/heads/$branch"
git branch --merged "$branch"
test -z "$(git remote)"
git fsck --no-dangling --no-progress
git pack-refs --all
git rerere gc
git worktree prune
git reflog expire --expire=90.days --expire-unreachable=90.days --all
git gc --quiet
git repack -d --geometric=2 --no-write-bitmap-index --quiet
git prune
git commit-graph write --reachable --changed-paths
git multi-pack-index write --bitmap
test -z "$(git status --short)"

printf '%s\n' dirty > hello.txt
git worktree add -q --cow --detach "$test_home/shared" HEAD
test "$(cat "$test_home/shared/hello.txt")" = hello
test "$(cat hello.txt)" = dirty
git worktree remove "$test_home/shared"
git restore hello.txt

upstream="$test_home/upstream.git"
git init --bare -q --template= "$upstream"
git clone -q --template= "$upstream" "$test_home/clone-a"
cd "$test_home/clone-a"
git checkout -qb work
printf '%s\n' one > file.txt
git add file.txt
GIT_AUTHOR_NAME=Joshua \
GIT_AUTHOR_EMAIL=joshua@example.com \
GIT_COMMITTER_NAME=Joshua \
GIT_COMMITTER_EMAIL=joshua@example.com \
    git commit -qm one
git push -q origin work
git --git-dir="$upstream" symbolic-ref -q HEAD refs/heads/work
git clone -q --template= "$upstream" "$test_home/clone-b"
cd "$test_home/clone-b"
git checkout -q -B work origin/work
printf '%s\n' two >> file.txt
git add file.txt
GIT_AUTHOR_NAME=Joshua \
GIT_AUTHOR_EMAIL=joshua@example.com \
GIT_COMMITTER_NAME=Joshua \
GIT_COMMITTER_EMAIL=joshua@example.com \
    git commit -qm two
git push -q origin work
cd "$test_home/clone-a"
printf '%s\n' three > side.txt
git add side.txt
GIT_AUTHOR_NAME=Joshua \
GIT_AUTHOR_EMAIL=joshua@example.com \
GIT_COMMITTER_NAME=Joshua \
GIT_COMMITTER_EMAIL=joshua@example.com \
    git commit -qm three
git fetch -q origin
git rebase -q origin/work
test "$(cat file.txt)" = "$(printf 'one\ntwo')"
test "$(cat side.txt)" = three
git push -q origin work
printf '%s\n' five >> side.txt
git add side.txt
GIT_AUTHOR_NAME=Joshua \
GIT_AUTHOR_EMAIL=joshua@example.com \
GIT_COMMITTER_NAME=Joshua \
GIT_COMMITTER_EMAIL=joshua@example.com \
    git commit -qm five
cd "$test_home/clone-b"
printf '%s\n' four >> file.txt
git add file.txt
GIT_AUTHOR_NAME=Joshua \
GIT_AUTHOR_EMAIL=joshua@example.com \
GIT_COMMITTER_NAME=Joshua \
GIT_COMMITTER_EMAIL=joshua@example.com \
    git commit -qm four
git fetch -q origin
git rebase -q origin/work
git push -q origin work
cd "$test_home/clone-a"
git fetch -q origin
git merge -q -m merge-upstream origin/work
test "$(git rev-list --merges --count HEAD)" = 1
test "$(cat file.txt)" = "$(printf 'one\ntwo\nfour')"
test "$(cat side.txt)" = "$(printf 'three\nfive')"
git push -q origin work
test -z "$(git status --short)"

git merge-octopus -h > "$test_home/merge-octopus-help" 2>&1
grep -q '^usage: git merge-octopus' "$test_home/merge-octopus-help"

octopus="$test_home/octopus"
git init -q --template= "$octopus"
cd "$octopus"
printf 'base\n' > base.txt
git add base.txt
git commit -qm base
octopus_base_branch=$(git branch --show-current)
octopus_base=$(git rev-parse HEAD)
for name in one two three; do
    git checkout -q -b "$name" "$octopus_base"
    printf '%s\n' "$name" > "$name.txt"
    git add "$name.txt"
    git commit -qm "$name"
done
git checkout -q -b topic "$octopus_base"
git merge -q --no-edit one two three
printf 'after\n' > after.txt
git add after.txt
git commit -qm after
git checkout -q "$octopus_base_branch"
printf 'upstream\n' > upstream.txt
git add upstream.txt
git commit -qm upstream
git checkout -q topic
git rebase -q --rebase-merges "$octopus_base_branch"
test "$(git rev-list --parents -n 1 HEAD^ | awk '{ print NF - 1 }')" = 3
for file in one.txt two.txt three.txt after.txt upstream.txt; do
    test -f "$file"
done
test -z "$(git status --short)"

# Submodules require the git-submodule script, its sh-setup/sh-i18n libs,
# and the submodule--helper builtin. Exercise the exact failure seen from
# npm (submodule update --init) end to end.
child="$test_home/child"
git init -q --template= "$child"
cd "$child"
printf '%s\n' child > child.txt
git add child.txt
GIT_AUTHOR_NAME=Joshua \
GIT_AUTHOR_EMAIL=joshua@example.com \
GIT_COMMITTER_NAME=Joshua \
GIT_COMMITTER_EMAIL=joshua@example.com \
    git commit -qm child
super="$test_home/super"
git init -q --template= "$super"
cd "$super"
printf '%s\n' super > super.txt
git add super.txt
GIT_AUTHOR_NAME=Joshua \
GIT_AUTHOR_EMAIL=joshua@example.com \
GIT_COMMITTER_NAME=Joshua \
GIT_COMMITTER_EMAIL=joshua@example.com \
    git commit -qm super
git -c protocol.file.allow=always submodule add -q "$child" child
GIT_AUTHOR_NAME=Joshua \
GIT_AUTHOR_EMAIL=joshua@example.com \
GIT_COMMITTER_NAME=Joshua \
GIT_COMMITTER_EMAIL=joshua@example.com \
    git commit -qm add-submodule
test -f child/child.txt
git submodule status -- child | grep -q child
git clone -q --template= "$super" "$test_home/super-clone"
cd "$test_home/super-clone"
git -c protocol.file.allow=always submodule update --init -q
test -f child/child.txt
test "$(git submodule status -- child | awk '{print $2}')" = child
git submodule update --init -q
test -z "$(git status --short)"
cd "$repo"
test -z "$(git status --short)"
