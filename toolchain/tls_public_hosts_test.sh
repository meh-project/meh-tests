#!/bin/sh
# Fetch large public HTTPS responses through http.Get. The bodies exceed the
# HTTP/2 default flow-control window, so this fails if the client does not
# credit received data back to the server. Skips when the hosts are unreachable.
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:?usage: tls_public_hosts_test.sh COMPILER}
hosts="github.com www.google.com"

for host in $hosts
do
	if ! curl -sS --max-time 8 -o /dev/null "https://$host/" 2>/dev/null; then
		echo "public HTTPS hosts: skipped (no network)"
		exit 0
	fi
done

tmpd=$(mktemp -d)
trap 'rm -rf "$tmpd"' EXIT HUP INT TERM
timeout=$(command -v gtimeout || command -v timeout)

MEH_CACHE_DIR="$tmpd/cache" "$compiler" build --stdlib "$root/stdlib" \
	"$test_root/toolchain/tls_public_hosts.meh" --stdlib "$root/stdlib" \
	-o "$tmpd/hosts" --force >"$tmpd/build.log" 2>&1 || {
	tail -120 "$tmpd/build.log" >&2
	exit 1
}

if ! MEHPROCS=1 "$timeout" -k 2 60 "$tmpd/hosts" >"$tmpd/run.log" 2>&1; then
	cat "$tmpd/run.log" >&2
	exit 1
fi
cat "$tmpd/run.log"
