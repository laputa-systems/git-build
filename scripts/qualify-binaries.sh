#!/bin/sh
set -eu

usage() {
    echo "usage: sh scripts/qualify-binaries.sh <prefix_dir>" >&2
}

if [ "$#" -ne 1 ]; then
    usage
    exit 1
fi

prefix_dir=$1
bin_dir="$prefix_dir/bin"
exec_dir="$prefix_dir/libexec/git-core"
git="$bin_dir/git"
shell="$bin_dir/git-shell"

fail() {
    echo "qualify: $1" >&2
    exit 1
}

note() {
    echo "qualify: $1"
}

test -d "$prefix_dir" || fail "$prefix_dir is not a directory"
test -d "$bin_dir" || fail "$bin_dir is missing"
test -d "$exec_dir" || fail "$exec_dir is missing"
test -f "$git" || fail "$git is missing"
test -f "$shell" || fail "$shell is missing"
test -x "$git" || fail "$git is not executable"
test -x "$shell" || fail "$shell is not executable"
test -x "$bin_dir/scalar" || fail "$bin_dir/scalar is missing"
test ! -L "$git" || fail "$git must not be a symlink"
test ! -L "$shell" || fail "git-shell must be a separate executable, not a symlink"
test ! -L "$bin_dir/scalar" || fail "scalar must be a separate executable, not a symlink"

for helper in git-receive-pack git-upload-archive git-upload-pack; do
    test -x "$bin_dir/$helper" || fail "$bin_dir/$helper is missing"
    test -L "$bin_dir/$helper" || fail "$bin_dir/$helper must be a symlink to git"
    target=$(readlink "$bin_dir/$helper")
    test "$target" = "git" || fail "$bin_dir/$helper links to $target, want git"
done

test -x "$exec_dir/git-shell" || fail "$exec_dir/git-shell is missing"
test ! -L "$exec_dir/git-shell" || fail "exec-dir git-shell must be a file, not a symlink"
test -x "$exec_dir/git-sh-i18n--envsubst" || fail "$exec_dir/git-sh-i18n--envsubst is missing"
test ! -L "$exec_dir/git-sh-i18n--envsubst" || fail "git-sh-i18n--envsubst must be a separate executable, not a symlink"
test -x "$exec_dir/git-remote-http" || fail "$exec_dir/git-remote-http is missing"
test ! -L "$exec_dir/git-remote-http" || fail "git-remote-http must be a separate executable, not a symlink"
test -f "$exec_dir/git-http-backend" && test -x "$exec_dir/git-http-backend" \
    && test ! -L "$exec_dir/git-http-backend" || fail "git-http-backend must be a separate executable"
test -L "$exec_dir/git-remote-https" || fail "$exec_dir/git-remote-https must be a symlink to git-remote-http"
target=$(readlink "$exec_dir/git-remote-https")
test "$target" = git-remote-http || fail "$exec_dir/git-remote-https links to $target, want git-remote-http"
# The helper's TLS stack is rustls-ffi with Graviola from the
# laputa-systems/graviola git checkout (scripts/check-rustls-graph.sh).
grep -a -q 'rustls-ffi/[0-9]' "$exec_dir/git-remote-http" \
    || fail "git-remote-http does not embed rustls-ffi"
grep -a -q '/git/checkouts/graviola-' "$exec_dir/git-remote-http" \
    || fail "git-remote-http does not embed Graviola from the git fork checkout"
test -x "$exec_dir/git-submodule" || fail "$exec_dir/git-submodule is missing"
test ! -L "$exec_dir/git-submodule" || fail "git-submodule must be a file, not a symlink"
for helper in git-merge-octopus git-merge-resolve git-merge-one-file; do
    test -x "$exec_dir/$helper" || fail "$exec_dir/$helper is missing"
    test ! -L "$exec_dir/$helper" || fail "$helper must be a file, not a symlink"
done
for lib in git-sh-setup git-sh-i18n; do
    test -s "$exec_dir/$lib" || fail "$exec_dir/$lib is missing"
    test ! -L "$exec_dir/$lib" || fail "$lib must be a file, not a symlink"
done
for helper in git-upload-pack git-receive-pack git-upload-archive git-submodule--helper; do
    test -x "$exec_dir/$helper" || fail "$exec_dir/$helper is missing"
    test -L "$exec_dir/$helper" || fail "$exec_dir/$helper must be a symlink to git"
    target=$(readlink "$exec_dir/$helper")
    test "$target" = "git" || fail "$exec_dir/$helper links to $target, want git"
done
for program in git scalar; do
    test -L "$exec_dir/$program" || fail "$exec_dir/$program must be a symlink"
    target=$(readlink "$exec_dir/$program")
    test "$target" = "../../bin/$program" || fail "$exec_dir/$program links to $target, want ../../bin/$program"
done

test -d "$prefix_dir/share/git-core/templates/hooks" || fail "share/git-core/templates/hooks is missing"
test -e "$prefix_dir/share/git-core/templates/info/exclude" || fail "share/git-core/templates/info/exclude is missing"

for omitted in git-cvsserver git-lfs git-filter-repo git-remote-ftp git-remote-ftps git-http-push; do
    test ! -e "$bin_dir/$omitted" || fail "$bin_dir/$omitted must be absent"
    test ! -e "$exec_dir/$omitted" || fail "$exec_dir/$omitted must be absent"
done

magic=$(od -A n -t x1 -N 4 "$git" | tr -d ' \n')
shell_magic=$(od -A n -t x1 -N 4 "$shell" | tr -d ' \n')
scalar_magic=$(od -A n -t x1 -N 4 "$bin_dir/scalar" | tr -d ' \n')
test "$magic" = "$shell_magic" || fail "git and git-shell are different file types"
test "$magic" = "$scalar_magic" || fail "git and scalar are different file types"

case "$magic" in
    7f454c46)
        kind=elf
        ;;
    cffaedfe|cafebabe|feedfacf)
        kind=macho
        ;;
    *)
        fail "$git has unrecognized magic $magic"
        ;;
esac

if [ "$kind" = "elf" ]; then
    command -v readelf >/dev/null || fail "readelf is required to qualify Linux binaries"

    host_arch=$(uname -m)
    case "$host_arch" in
        arm64|aarch64) host_arch=arm64 ;;
        x86_64|amd64) host_arch=x86_64 ;;
    esac

    for bin in "$git" "$shell" "$bin_dir/scalar" "$exec_dir/git-remote-http" "$exec_dir/git-http-backend"; do
        name=$(basename "$bin")
        headers=$(readelf -lW "$bin")
        dynamic=$(readelf -dW "$bin" 2>/dev/null || true)
        versions=$(readelf -VW "$bin" 2>/dev/null || true)

        echo "$headers" | grep -q "INTERP" && fail "$bin has PT_INTERP, want static"
        echo "$dynamic" | grep -q "NEEDED" && fail "$bin has DT_NEEDED, want static"
        echo "$dynamic" | grep -q "TEXTREL" && fail "$bin has text relocations"
        echo "$versions" | grep -q "GLIBC" && fail "$bin references glibc"

        machine=$(readelf -h "$bin" | sed -n 's/^ *Machine: *//p')
        etype=$(readelf -h "$bin" | sed -n 's/^ *Type: *//p')
        case "$etype" in
            DYN*) ;;
            *) fail "$bin has ELF type $etype, want DYN (static PIE)" ;;
        esac
        case "$machine" in
            "Advanced Micro Devices X86-64")
                elf_arch=x86_64
                ;;
            AArch64)
                elf_arch=arm64
                ;;
            *)
                fail "$bin has unexpected machine $machine"
                ;;
        esac
        note "$name: ELF $machine $etype, static PIE (no INTERP/NEEDED)"

        stack_flags=$(echo "$headers" | awk '$1 == "GNU_STACK" { print $(NF-1)$NF }')
        case "$stack_flags" in
            *E*) fail "$bin has executable stack ($stack_flags)" ;;
        esac

        echo "$headers" | awk '$1 == "LOAD" { flags=""; for (i = 7; i < NF; i++) flags = flags $i; if (flags ~ /W/ && flags ~ /E/) found=1 } END { exit !found }' \
            && fail "$bin has a W+X LOAD segment"

        echo "$headers" | grep -q "GNU_RELRO" || fail "$bin has no GNU_RELRO"
        note "$name: non-executable stack, no W+X, GNU_RELRO present"
    done
    if [ "$(uname -s)" = Linux ] && [ "$elf_arch" = "$host_arch" ]; then
        "$git" --version >/dev/null || fail "$git --version failed to execute"
        "$bin_dir/scalar" version >/dev/null || fail "$bin_dir/scalar version failed to execute"
        note "git: executes ($("$git" --version))"
    else
        note "git: skipping exec smoke (binary Linux $elf_arch, host $(uname -s) $host_arch)"
    fi
else
    command -v otool >/dev/null || fail "otool is required to qualify macOS binaries"
    command -v codesign >/dev/null || fail "codesign is required to qualify macOS binaries"

    for bin in "$git" "$shell" "$bin_dir/scalar" "$exec_dir/git-remote-http" "$exec_dir/git-http-backend"; do
        name=$(basename "$bin")
        mh=$(otool -hv "$bin")
        echo "$mh" | grep -q "ARM64" || fail "$bin is not arm64"
        echo "$mh" | grep -q "PIE" || fail "$bin is not PIE"

        build_version=$(otool -l "$bin" | awk '/LC_BUILD_VERSION/{found=1} found && /minos/{print $2; exit}')
        test -n "$build_version" || fail "$bin has no LC_BUILD_VERSION minos"
        major=${build_version%%.*}
        test "$major" -ge 15 2>/dev/null || fail "$bin minos $build_version is below the 15.0 floor"

        libs=$(otool -L "$bin")
        bad_libs=$(printf '%s\n' "$libs" | sed '1d' | awk '$1 !~ /^\/(usr\/lib|System\/Library)\// { print $1 }')
        test -z "$bad_libs" || fail "$bin links non-system libraries: $bad_libs"
        tls_libs=$(printf '%s\n' "$libs" | sed '1d' | awk '$1 ~ /lib(ssl|crypto|curl)[.0-9]*\.dylib$/ { print $1 }')
        test -z "$tls_libs" || fail "$bin links a system TLS or curl library: $tls_libs"

        codesign -v "$bin" 2>/dev/null || fail "$bin signature is invalid"
        note "$name: Mach-O arm64 PIE, minos $build_version, system-only dylibs, signature valid"
    done

    "$git" --version >/dev/null || fail "$git --version failed to execute"
    "$bin_dir/scalar" version >/dev/null || fail "$bin_dir/scalar version failed to execute"
    note "git: executes ($("$git" --version))"
fi

note "qualified $prefix_dir"
