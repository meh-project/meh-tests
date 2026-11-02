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

MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" \
	MEH_TLS_SERVER_PORT=19610 MEHPROCS=1 "$tmpd/server" \
	>"$tmpd/server.out" 2>"$tmpd/server.err" &
server_pid=$!
sleep 1

set +e
printf 'GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' |
	openssl s_client -connect 127.0.0.1:19610 -tls1_2 \
	-cipher ECDHE-RSA-AES256-GCM-SHA384 -quiet \
	>"$tmpd/client.out" 2>"$tmpd/client.err"
client_rc=$?
set -u

if [ "$client_rc" -eq 0 ] || rg -q 'HTTP/1\.1|tls http ok' "$tmpd/client.out"; then
	echo "unsupported cipher was accepted"
	exit 1
fi
echo "unsupported cipher rejected"
