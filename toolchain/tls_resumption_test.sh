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
	if [ "$server_pid" -ne 0 ]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
	rm -rf "$tmpd"
}
trap cleanup EXIT

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmpd/key.pem" -out "$tmpd/cert.pem" -days 1 \
	-subj '/CN=localhost' -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' >/dev/null 2>&1
openssl x509 -in "$tmpd/cert.pem" -outform DER -out "$tmpd/cert.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/key.pem" -outform DER -out "$tmpd/key.der"

MEH_CACHE_DIR="$tmpd/cache"  MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	"$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/tls_resumption_server.meh" -o "$tmpd/server" --force >/dev/null
MEH_CACHE_DIR="$tmpd/cache"  MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	"$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/tls_resumption_client.meh" -o "$tmpd/client" --force >/dev/null

MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" MEH_TLS_REQUIRE_EARLY=1 MEH_TLS_SERVER_PORT=19660 MEHPROCS=1 \
	"$tmpd/server" >"$tmpd/server.out" 2>"$tmpd/server.err" &
server_pid=$!
sleep 1
MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost MEH_TLS_SERVER_PORT=19660 MEHPROCS=1 \
	MEH_CACHE_DIR="$tmpd/cache" "$tmpd/client"
wait "$server_pid"
server_pid=0

MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" MEH_TLS_EARLY_ACCEPT=0 MEH_TLS_SERVER_PORT=19663 MEHPROCS=1 \
	"$tmpd/server" >"$tmpd/reject-server.out" 2>"$tmpd/reject-server.err" &
server_pid=$!
sleep 1
MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost MEH_TLS_SERVER_PORT=19663 MEH_TLS_EXPECT_EARLY=reject MEHPROCS=1 \
	MEH_CACHE_DIR="$tmpd/cache" "$tmpd/client"
wait "$server_pid"
server_pid=0
echo "TLS 1.3 early-data rejection ok"

MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" MEH_TLS_SERVER_PORT=19664 MEHPROCS=1 \
	"$tmpd/server" >"$tmpd/oversize-server.out" 2>"$tmpd/oversize-server.err" &
server_pid=$!
sleep 1
oversize_status=0
MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost MEH_TLS_SERVER_PORT=19664 MEH_TLS_EARLY_OVERSIZE=1 MEHPROCS=1 \
	MEH_CACHE_DIR="$tmpd/cache" "$tmpd/client" >"$tmpd/oversize-client.out" 2>"$tmpd/oversize-client.err" || oversize_status=$?
test "$oversize_status" -ne 0
wait "$server_pid" 2>/dev/null || true
server_pid=0
echo "TLS 1.3 early-data size limit ok"

printf 'hello early' >"$tmpd/early.txt"
MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" MEH_TLS_EARLY_ACCEPT=0 MEH_TLS_SERVER_PORT=19661 MEHPROCS=1 \
	"$tmpd/server" >"$tmpd/openssl-server.out" 2>"$tmpd/openssl-server.err" &
server_pid=$!
sleep 1
openssl s_client -connect 127.0.0.1:19661 -tls1_3 -groups X25519 -CAfile "$tmpd/cert.pem" \
	-sess_out "$tmpd/openssl-session.pem" -prexit -brief -quiet -ign_eof </dev/null \
	>"$tmpd/openssl-first.out" 2>&1
test -s "$tmpd/openssl-session.pem"
second_status=0
openssl s_client -connect 127.0.0.1:19661 -tls1_3 -groups X25519 -CAfile "$tmpd/cert.pem" \
	-sess_in "$tmpd/openssl-session.pem" -early_data "$tmpd/early.txt" -prexit -ignore_unexpected_eof </dev/null \
	>"$tmpd/openssl-second.out" 2>&1 || second_status=$?
test "$second_status" -eq 0
if ! grep -q 'Reused, TLSv1' "$tmpd/openssl-second.out"
then
	sed -n '1,120p' "$tmpd/openssl-second.out"
	exit 1
fi
if ! grep -q 'Early data was rejected' "$tmpd/openssl-second.out"
then
	sed -n '1,140p' "$tmpd/openssl-second.out"
	exit 1
fi
if ! wait "$server_pid"
then
	cat "$tmpd/openssl-server.out" "$tmpd/openssl-server.err"
	exit 1
fi
server_pid=0
echo "OpenSSL TLS 1.3 session resumption ok"
