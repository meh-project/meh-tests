#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc}
runtime_args=${MEH_TEST_RUNTIME_ARGS:-}
tmpd=$(mktemp -d)
server_pid=0
. "$test_root/security/sec3_supervisor.sh"

supports_mlkem()
{
	"$1" list -tls1_3 -tls-groups 2>/dev/null |
		tr ':' '\n' | grep -qx X25519MLKEM768
}

openssl_tool=${MEH_OPENSSL:-}
if [ -n "$openssl_tool" ]; then
	[ -x "$openssl_tool" ] || { echo "MEH_OPENSSL is not executable: $openssl_tool" >&2; exit 2; }
	supports_mlkem "$openssl_tool" || { echo "MEH_OPENSSL does not support X25519MLKEM768: $openssl_tool" >&2; exit 2; }
else
	for candidate in \
		/opt/homebrew/opt/openssl@3/bin/openssl \
		/usr/local/opt/openssl@3/bin/openssl \
		"$(command -v openssl 2>/dev/null || true)"
	do
		if [ -x "$candidate" ] && supports_mlkem "$candidate"; then
			openssl_tool=$candidate
			break
		fi
	done
fi
[ -n "$openssl_tool" ] || { echo "OpenSSL with X25519MLKEM768 support is required" >&2; exit 77; }
echo "OpenSSL peer: $openssl_tool ($("$openssl_tool" version))"

cleanup()
{
	status=$?
	sec3_stop "$server_pid"
	if [ "$status" -eq 0 ]; then rm -rf "$tmpd"; else echo "TLS PQ diagnostics retained: $tmpd" >&2; fi
	exit "$status"
}
trap cleanup EXIT

"$openssl_tool" req -x509 -newkey rsa:2048 -nodes \
	-keyout "$tmpd/key.pem" -out "$tmpd/cert.pem" -days 1 \
	-subj '/CN=localhost' \
	-addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' >/dev/null 2>&1
"$openssl_tool" x509 -in "$tmpd/cert.pem" -outform DER -out "$tmpd/cert.der"
"$openssl_tool" pkcs8 -topk8 -nocrypt -in "$tmpd/key.pem" -outform DER -out "$tmpd/key.der"

MEH_CACHE_DIR="$tmpd/cache"  \
	MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	"$compiler" build --stdlib "$root/stdlib" $runtime_args "$test_root/toolchain/tls_client_fixture.meh" \
	-o "$tmpd/client" --force >/dev/null
MEH_CACHE_DIR="$tmpd/cache"  \
	MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	"$compiler" build --stdlib "$root/stdlib" $runtime_args "$test_root/toolchain/tls_server_fixture.meh" \
	-o "$tmpd/server" --force >/dev/null

run_meh_pair_once()
{
	port=$(sec3_free_port)
	ready="$tmpd/meh-server.ready"
	rm -f "$ready"
	MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" \
		MEH_TLS_KEY_EXCHANGE_GROUP=4588 MEH_TLS_SERVER_PORT="$port" MEH_TLS_READY_FILE="$ready" MEH_TLS_TIMEOUT=20 MEHPROCS=1 \
		"$tmpd/server" >"$tmpd/meh-server.out" 2>"$tmpd/meh-server.err" &
	server_pid=$!
	sec3_wait_ready "$server_pid" "$ready" "$tmpd/meh-server.err"
	if [ "$SEC3_READY_PORT" != "$port" ] || ! MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost \
		MEH_TLS_KEY_EXCHANGE_GROUP=4588 MEH_TLS_SERVER_PORT="$SEC3_READY_PORT" \
		MEH_TLS_TIMEOUT=20 MEHPROCS=1 "$tmpd/client" \
		>"$tmpd/meh-client.out" 2>"$tmpd/meh-client.err"; then
		sec3_stop "$server_pid"
		server_pid=0
		return 1
	fi
	if ! wait "$server_pid"; then
		server_pid=0
		return 1
	fi
	server_pid=0
}

attempt=1
while [ "$attempt" -le 3 ]; do
	if run_meh_pair_once; then break; fi
	attempt=$((attempt + 1))
done
if [ "$attempt" -gt 3 ]; then
	echo "Meh ML-KEM-768 client failed" >&2
	sed -n '1,120p' "$tmpd/meh-client.out" "$tmpd/meh-client.err" >&2
	sed -n '1,120p' "$tmpd/meh-server.out" "$tmpd/meh-server.err" >&2
	exit 1
fi
echo "Meh ML-KEM-768 hybrid handshake ok"

openssl_port=$(sec3_free_port)
"$openssl_tool" s_server -accept "$openssl_port" -cert "$tmpd/cert.pem" -key "$tmpd/key.pem" \
	-tls1_3 -groups X25519MLKEM768 -quiet \
	>"$tmpd/openssl-server.out" 2>"$tmpd/openssl-server.err" &
server_pid=$!
if sec3_wait_tcp "$server_pid" "$openssl_port" "$tmpd/openssl-server.err"; then
	MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost \
		MEH_TLS_KEY_EXCHANGE_GROUP=4588 MEH_TLS_SERVER_PORT="$openssl_port" \
		MEH_TLS_TIMEOUT=5 MEHPROCS=1 "$tmpd/client" \
		>"$tmpd/openssl-client.out" 2>"$tmpd/openssl-client.err"
	kill "$server_pid" 2>/dev/null || true
	wait "$server_pid" 2>/dev/null || true
	server_pid=0
	echo "Meh client -> OpenSSL X25519MLKEM768 ok"
	port=$(sec3_free_port)
	ready="$tmpd/meh-server-interop.ready"
	MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" \
		MEH_TLS_KEY_EXCHANGE_GROUP=4588 MEH_TLS_SERVER_PORT="$port" MEH_TLS_READY_FILE="$ready" MEHPROCS=1 \
		"$tmpd/server" >"$tmpd/meh-server-interop.out" 2>"$tmpd/meh-server-interop.err" &
	server_pid=$!
	sec3_wait_ready "$server_pid" "$ready" "$tmpd/meh-server-interop.err"
	"$openssl_tool" s_client -connect "127.0.0.1:$SEC3_READY_PORT" -tls1_3 \
		-groups X25519MLKEM768 -CAfile "$tmpd/cert.pem" \
		-servername localhost -verify_return_error </dev/null \
		>"$tmpd/openssl-client-meh.out" 2>"$tmpd/openssl-client-meh.err"
	wait "$server_pid"
	server_pid=0
	echo "OpenSSL client -> Meh X25519MLKEM768 ok"
else
	wait "$server_pid" 2>/dev/null || true
	server_pid=0
	echo "OpenSSL X25519MLKEM768 unavailable; interoperability cannot be accepted" >&2
	exit 77
fi
