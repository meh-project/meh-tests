#!/bin/sh
set -eu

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
		kill "$server_pid" 2>/dev/null || true
		wait "$server_pid" 2>/dev/null || true
	fi
	rm -rf "$tmpd"
}
trap cleanup EXIT

openssl req -x509 -newkey rsa:2048 -nodes \
	-keyout "$tmpd/key.pem" -out "$tmpd/cert.pem" -days 1 \
	-subj '/CN=localhost' \
	-addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' >/dev/null 2>&1
openssl x509 -in "$tmpd/cert.pem" -outform DER -out "$tmpd/cert.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/key.pem" -outform DER -out "$tmpd/key.der"

MEH_CACHE_DIR="$tmpd/cache"  \
	MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	"$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/tls_server_fixture.meh" \
	-o "$tmpd/server" --force >/dev/null
MEH_CACHE_DIR="$tmpd/cache"  \
	MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	"$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/tls_client_fixture.meh" \
	-o "$tmpd/client" --force >/dev/null

run_case()
{
	port=$1
	clientProtocol=$2
	output=$3
	MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" \
		MEH_TLS_SERVER_PORT="$port" MEH_TLS_ALPN=h2 MEHPROCS=1 "$tmpd/server" \
		>"$tmpd/server-$port.out" 2>"$tmpd/server-$port.err" &
	server_pid=$!
	sleep 1
	openssl s_client \
		-connect "127.0.0.1:$port" -tls1_3 -groups X25519 \
		-ciphersuites TLS_AES_128_GCM_SHA256 -CAfile "$tmpd/cert.pem" \
		-servername localhost -verify_return_error -alpn "$clientProtocol" \
		-tlsextdebug </dev/null >"$output" 2>&1
	wait "$server_pid"
	server_pid=0
}

run_case 19660 h2 "$tmpd/matched.out"
rg -q 'ALPN protocol: h2' "$tmpd/matched.out"
echo "ALPN selection accepted"

run_case 19661 http/1.1 "$tmpd/mismatch.out"
if rg -q 'ALPN protocol:' "$tmpd/mismatch.out"; then
	 echo "unexpected ALPN selection on mismatch" >&2
	 exit 1
fi
echo "ALPN mismatch left protocol unselected"

openssl s_server -accept 19662 -cert "$tmpd/cert.pem" -key "$tmpd/key.pem" \
	-tls1_3 -groups X25519 -ciphersuites TLS_AES_128_GCM_SHA256 -alpn h2 \
	-quiet >"$tmpd/openssl.out" 2>"$tmpd/openssl.err" &
server_pid=$!
sleep 1
MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost \
	MEH_TLS_SERVER_PORT=19662 MEH_TLS_TIMEOUT=5 MEH_TLS_ALPN=h2 MEHPROCS=1 \
	"$tmpd/client" >"$tmpd/client.out" 2>"$tmpd/client.err"
kill "$server_pid" 2>/dev/null || true
wait "$server_pid" 2>/dev/null || true
server_pid=0
echo "client ALPN selection reported"
