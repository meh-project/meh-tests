#!/bin/sh
# Assert that a verified public HTTPS handshake and fetch complete quickly.
# The handshake must not be dominated by certificate-signature CPU work.
# Skips when the host is unreachable.
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:?usage: tls_timing_test.sh COMPILER}
host=${MEH_TLS_TIMING_HOST:-grimdork.net}

if ! curl -sS --max-time 8 -o /dev/null "https://$host/" 2>/dev/null; then
	echo "tls timing: skipped (no network to $host)"
	exit 0
fi

tmpd=$(mktemp -d)
trap 'rm -rf "$tmpd"' EXIT HUP INT TERM
timeout=$(command -v gtimeout || command -v timeout)

MEH_CACHE_DIR="$tmpd/cache" "$compiler" build --stdlib "$root/stdlib" \
	"$test_root/toolchain/tls_timing.meh" --stdlib "$root/stdlib" \
	-o "$tmpd/timing" --force >"$tmpd/build.log" 2>&1 || {
	tail -120 "$tmpd/build.log" >&2
	exit 1
}

if ! MEHPROCS=1 "$timeout" -k 2 30 "$tmpd/timing" >"$tmpd/run.log" 2>&1; then
	cat "$tmpd/run.log" >&2
	exit 1
fi
cat "$tmpd/run.log"
