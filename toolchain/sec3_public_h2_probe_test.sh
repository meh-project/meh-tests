#!/bin/sh
# A release-only public probe: no diagnostic endpoint override is accepted.
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:?usage: sec3_public_h2_probe_test.sh COMPILER}
runtime_args=${MEH_TEST_RUNTIME_ARGS:-}
tmpd=$(mktemp -d)
cleanup()
{
	status=$?
	if [ "$status" -eq 0 ]; then rm -rf "$tmpd"; else echo "public HTTP/2 diagnostics retained: $tmpd" >&2; fi
	exit "$status"
}
trap cleanup EXIT HUP INT TERM
bound=$(command -v gtimeout || command -v timeout)

MEH_CACHE_DIR="$tmpd/cache" "$compiler" build --stdlib "$root/stdlib" $runtime_args \
	"$test_root/toolchain/sec3_public_h2_probe.meh" -o "$tmpd/probe" --force >"$tmpd/build.log" 2>&1 || {
	tail -120 "$tmpd/build.log" >&2
	exit 1
}
"$bound" -k 2 30 "$tmpd/probe" >"$tmpd/probe.log" 2>&1 || {
	tail -120 "$tmpd/probe.log" >&2
	exit 1
}
if ! rg -q '^SEC-3 public HTTP/2 probe passed: 2[0-9][0-9]$' "$tmpd/probe.log"; then
	echo 'public HTTP/2 probe returned no accepted 2xx result' >&2
	tail -120 "$tmpd/probe.log" >&2 || true
	exit 1
fi
cat "$tmpd/probe.log"
