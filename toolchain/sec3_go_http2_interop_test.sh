#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:?usage: sec3_go_http2_interop_test.sh COMPILER}
tmpd=$(mktemp -d)
trap 'rm -rf "$tmpd"' EXIT HUP INT TERM
bound=$(command -v gtimeout || command -v timeout)
"$bound" -k 2 600 go build -o "$tmpd/go-http2-peer" "$test_root/security/sec3_go_http2_fixture.go" >"$tmpd/build.log" 2>&1 || { cat "$tmpd/build.log" >&2; exit 1; }
"$bound" -k 2 120 "$tmpd/go-http2-peer" "$test_root" "$compiler"
