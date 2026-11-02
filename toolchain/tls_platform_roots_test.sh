#!/bin/sh
# Exercise the macOS CA bundle with both EC and RSA public certificate paths.
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:?usage: tls_platform_roots_test.sh COMPILER}

if [ "$(uname -s)" != Darwin ] || [ ! -r /etc/ssl/cert.pem ]; then
	echo 'platform TLS roots: skipped (macOS CA bundle unavailable)'
	exit 0
fi

tmpd=$(mktemp -d)
trap 'rm -rf "$tmpd"' EXIT HUP INT TERM
timeout=$(command -v gtimeout || command -v timeout)

MEH_CACHE_DIR="$tmpd/cache" "$compiler" build --stdlib "$root/stdlib" \
	"$test_root/toolchain/tls_client_fixture.meh" --stdlib "$root/stdlib" \
	-o "$tmpd/client" --force >"$tmpd/build.log" 2>&1 || {
	tail -120 "$tmpd/build.log" >&2
	exit 1
}

for host in example.com grimdork.net
do
	MEH_TLS_CA_PEM=/etc/ssl/cert.pem MEH_TLS_HOST="$host" MEH_TLS_SERVER_PORT=443 \
		MEH_TLS_TIMEOUT=12 MEHPROCS=1 "$timeout" -k 2 30 "$tmpd/client" \
		>"$tmpd/$host.log" 2>&1 || {
			cat "$tmpd/$host.log" >&2
			exit 1
		}
done

echo 'platform TLS roots: EC and RSA chains accepted'
