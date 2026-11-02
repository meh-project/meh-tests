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

openssl ecparam -name prime256v1 -genkey -noout -out "$tmpd/key.pem"
openssl req -new -x509 -key "$tmpd/key.pem" -out "$tmpd/cert.pem" -days 1 \
	-subj '/CN=localhost' \
	-addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' >/dev/null 2>&1
openssl x509 -in "$tmpd/cert.pem" -outform DER -out "$tmpd/cert.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/key.pem" -outform DER -out "$tmpd/key.der"

MEH_CACHE_DIR="$tmpd/cache"  \
	MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	"$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/tls_client_fixture.meh" \
	-o "$tmpd/client" --force >/dev/null
MEH_CACHE_DIR="$tmpd/cache"  \
	MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	"$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/tls_server_fixture.meh" \
	-o "$tmpd/server" --force >/dev/null

openssl s_server -accept 19683 -cert "$tmpd/cert.pem" -key "$tmpd/key.pem" \
	-tls1_3 -groups X25519 -ciphersuites TLS_AES_128_GCM_SHA256 -quiet \
	>"$tmpd/server.out" 2>"$tmpd/server.err" &
server_pid=$!
sleep 1
MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost \
	MEH_TLS_SERVER_PORT=19683 MEH_TLS_TIMEOUT=5 MEHPROCS=1 "$tmpd/client" \
	>"$tmpd/client.out" 2>"$tmpd/client.err"
kill "$server_pid" 2>/dev/null || true
wait "$server_pid" 2>/dev/null || true
server_pid=0
echo "Meh client -> OpenSSL ECDSA P-256 server ok"

MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" \
	MEH_TLS_SERVER_PORT=19684 MEHPROCS=1 "$tmpd/server" \
	>"$tmpd/meh-server.out" 2>"$tmpd/meh-server.err" &
server_pid=$!
sleep 1
openssl s_client -connect 127.0.0.1:19684 -tls1_3 -groups X25519 \
	-ciphersuites TLS_AES_128_GCM_SHA256 -CAfile "$tmpd/cert.pem" \
	-servername localhost -verify_return_error </dev/null \
	>"$tmpd/openssl-client.out" 2>&1
wait "$server_pid"
server_pid=0
echo "OpenSSL client -> Meh ECDSA P-256 server ok"
