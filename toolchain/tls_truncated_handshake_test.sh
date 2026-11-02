#!/bin/zsh
set -u

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-}
if [ -z "$compiler" ]; then
	compiler=$root/build/mehc-selfhost
	[ -x "$compiler" ] || compiler=${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc
fi
tmpd=$(mktemp -d)
server_pid=0
cleanup()
{
	if [ "$server_pid" -ne 0 ]; then
		kill "$server_pid" 2>/dev/null
		wait "$server_pid" 2>/dev/null
	fi
	rm -rf "$tmpd"
}
trap cleanup EXIT

openssl req -x509 -newkey rsa:2048 -keyout "$tmpd/key.pem" -out "$tmpd/cert.pem" \
	-days 1 -nodes -subj /CN=localhost >/dev/null 2>&1 || exit 1
openssl x509 -in "$tmpd/cert.pem" -outform DER -out "$tmpd/cert.der" || exit 1
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/key.pem" -outform DER -out "$tmpd/key.der" || exit 1

MEH_CACHE_DIR="$tmpd/cache"  \
	MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	"$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/tls_http_server_fixture.meh" \
	-o "$tmpd/server" --force >/dev/null 2>&1 || exit 1
"$root/tests/meh-test/build.sh" "$compiler" "$tmpd/meh-test" || exit 1

MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" \
	MEH_TLS_SERVER_PORT=19611 MEH_TLS_TIMEOUT=2 MEHPROCS=1 "$tmpd/server" \
	>"$tmpd/server.out" 2>"$tmpd/server.err" &
server_pid=$!
sleep 1

"$tmpd/meh-test" tcp-truncated 19611
rc=$?
if [ "$rc" -ne 0 ]; then
	echo "truncated handshake was not rejected"
	exit 1
fi
echo "truncated handshake rejected"
