#!/bin/sh
# The driver compiles isolated Meh fixtures and owns bounded local peers.
set -eu
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc}
tmpd=$(mktemp -d)
driver_pid=0
cleanup()
{
	if [ "$driver_pid" -ne 0 ]; then
		kill "$driver_pid" 2>/dev/null || true
		wait "$driver_pid" 2>/dev/null || true
	fi
	rm -rf "$tmpd"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
bound=$(command -v gtimeout || command -v timeout)
"$bound" -k 2 600 go build -o "$tmpd/certificate-fixture" \
	"$test_root/security/certificate_fixture.go" >"$tmpd/build.log" 2>&1 || {
	cat "$tmpd/build.log" >&2
	exit 1
}
"$tmpd/certificate-fixture" "$test_root" "$compiler" &
driver_pid=$!
wait "$driver_pid"
driver_pid=0
