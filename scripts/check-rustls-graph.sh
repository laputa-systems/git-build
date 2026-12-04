#!/bin/sh
set -eu

# Fail unless the patched rustls-ffi resolves Graviola and rustls-graviola
# from the laputa-systems/graviola fork and no other crypto provider or
# OpenSSL binding is in its normal dependency graph for the target.
# Usage: sh scripts/check-rustls-graph.sh <rustls-ffi-source> <rust-target>

if [ "$#" -ne 2 ]; then
    echo "usage: sh scripts/check-rustls-graph.sh <rustls-ffi-source> <rust-target>" >&2
    exit 1
fi

source_dir=$1
target=$2
fork='https://github.com/laputa-systems/graviola?rev='

tree=$(cd "$source_dir" && cargo tree --locked --no-default-features --features graviola \
    --target "$target" -e normal --prefix none --format '{p}')
test -n "$tree" || { echo "check-rustls-graph: cargo tree printed nothing" >&2; exit 1; }

awk -v fork="$fork" '
    { sub(/ \(\*\)$/, "") }
    $1 == "rustls-ffi" { ffi = 1 }
    $1 == "graviola" || $1 == "rustls-graviola" {
        seen[$1] = 1
        if (index($3, "(" fork) != 1) {
            print "check-rustls-graph: " $1 " does not come from the laputa-systems/graviola fork: " $0 > "/dev/stderr"
            bad = 1
        }
    }
    $1 == "ring" || $1 == "aws-lc-rs" || $1 == "aws-lc-sys" || $1 == "aws-lc-fips-sys" \
        || $1 == "openssl" || $1 == "openssl-sys" || $1 == "native-tls" || $1 == "boring-sys" {
        print "check-rustls-graph: forbidden crypto dependency: " $0 > "/dev/stderr"
        bad = 1
    }
    END {
        if (!ffi || !seen["graviola"] || !seen["rustls-graviola"]) {
            print "check-rustls-graph: rustls-ffi, graviola or rustls-graviola is missing" > "/dev/stderr"
            bad = 1
        }
        exit bad
    }
' <<TREE
$tree
TREE
printf 'rustls-ffi uses Graviola from %s for %s\n' "$fork" "$target"
