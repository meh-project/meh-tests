#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/meh-http-connect.XXXXXX")
server_pid=0
proxy_pid=0

cleanup()
{
	if [ "$proxy_pid" -ne 0 ]; then kill "$proxy_pid" 2>/dev/null || true; wait "$proxy_pid" 2>/dev/null || true; fi
	if [ "$server_pid" -ne 0 ]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
	rm -rf "$tmp"
}
trap cleanup EXIT HUP INT TERM

fail()
{
	echo "http_connect_proxy_test: $*" >&2
	exit 1
}

openssl req -x509 -newkey rsa:2048 -nodes \
	-keyout "$tmp/key.pem" -out "$tmp/cert.pem" -days 1 \
	-subj '/CN=localhost' \
	-addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' >/dev/null 2>&1
openssl x509 -in "$tmp/cert.pem" -outform DER -out "$tmp/cert.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmp/key.pem" -outform DER -out "$tmp/key.der"

MEH_CACHE_DIR="$tmp/cache" "$compiler" build --stdlib "$root/stdlib" \
	"$root/tests/meh-test" -o "$tmp/meh-test" --force >/dev/null
MEH_CACHE_DIR="$tmp/cache" "$compiler" build --stdlib "$root/stdlib" \
	"$test_root/toolchain/tls_http_server_fixture.meh" -o "$tmp/server" --force >/dev/null
MEH_CACHE_DIR="$tmp/cache" "$compiler" build --stdlib "$root/stdlib" \
	"$test_root/toolchain/http_connect_proxy.meh" -o "$tmp/client" --force >/dev/null

tls_port=$((20000 + $$ % 1000))
proxy_port=$((21000 + $$ % 1000))
MEH_TLS_CERT_DER="$tmp/cert.der" MEH_TLS_KEY_DER="$tmp/key.der" \
	MEH_TLS_SERVER_PORT="$tls_port" MEHPROCS=2 \
	"$tmp/server" >"$tmp/server.out" 2>"$tmp/server.err" &
server_pid=$!
MEHPROCS=2 "$tmp/meh-test" connect-proxy-server "$proxy_port" localhost "$tls_port" "$tmp/proxy-seen" \
	>"$tmp/proxy.out" 2>"$tmp/proxy.err" &
proxy_pid=$!
sleep 1

HTTPS_PROXY="http://127.0.0.1:$proxy_port" https_proxy="http://127.0.0.1:$proxy_port" \
	HTTP_PROXY= http_proxy= ALL_PROXY= all_proxy= NO_PROXY= no_proxy= \
	MEH_TLS_CA_DER="$tmp/cert.der" MEH_TLS_SERVER_PORT="$tls_port" \
	perl -e 'alarm 20; exec @ARGV' "$tmp/client" >"$tmp/client.out" 2>"$tmp/client.err" || {
		cat "$tmp/client.out" "$tmp/client.err" "$tmp/proxy.err" >&2 2>/dev/null || true
		fail "HTTPS CONNECT request failed"
	}

[ -f "$tmp/proxy-seen" ] || fail "client bypassed the CONNECT proxy"
echo "HTTPS CONNECT proxy: ok"
