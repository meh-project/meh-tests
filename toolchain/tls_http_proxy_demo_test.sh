#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc}
tmpd=$(mktemp -d)
server_pid=0
cleanup()
{
	status=$?
	if [ "$server_pid" -ne 0 ]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
	rm -rf "$tmpd"
	exit "$status"
}
trap cleanup EXIT

openssl req -x509 -newkey rsa:2048 -nodes \
	-keyout "$tmpd/key.pem" -out "$tmpd/cert.pem" -days 1 \
	-subj '/CN=localhost' \
	-addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' >/dev/null 2>&1
openssl x509 -in "$tmpd/cert.pem" -outform DER -out "$tmpd/cert.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/key.pem" -outform DER -out "$tmpd/key.der"

MEH_CACHE_DIR="$tmpd/cache"  "$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/tls_http_proxy_demo.meh" \
	--stdlib "$root/stdlib" \
	-o "$tmpd/demo" --force >/dev/null
MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" \
	MEH_HTTP_PORT=19580 MEH_HTTPS_PORT=19543 \
	MEH_HTTP_PROXY_SERVER_ONLY=true MEHPROCS=4 \
	"$tmpd/demo" >"$tmpd/demo.out" 2>"$tmpd/demo.err" &
server_pid=$!

attempt=1
while [ "$attempt" -le 30 ]; do
	if curl --ipv4 --fail --silent --show-error --max-time 2 "http://127.0.0.1:19580/" >"$tmpd/plain.out" 2>/dev/null; then
		break
	fi
	if ! kill -0 "$server_pid" 2>/dev/null; then
		cat "$tmpd/demo.out" "$tmpd/demo.err" >&2
		exit 1
	fi
	attempt=$((attempt + 1))
	sleep 1
done
[ "$attempt" -le 30 ] || { cat "$tmpd/demo.out" "$tmpd/demo.err" >&2; exit 1; }
grep -Fxq 'coroutine http ok' "$tmpd/plain.out"

if curl --ipv4 --fail --silent --show-error --max-time 5 "https://127.0.0.1:19543/health" >"$tmpd/untrusted.out" 2>/dev/null; then
	echo "untrusted self-signed certificate accepted" >&2
	exit 1
fi
curl --ipv4 --fail --silent --show-error --max-time 5 --cacert "$tmpd/cert.pem" \
	"https://127.0.0.1:19543/health" >"$tmpd/trusted.out"
grep -Fxq 'coroutine https ok' "$tmpd/trusted.out"
curl --ipv4 --fail --silent --show-error --max-time 5 --cacert "$tmpd/cert.pem" \
	"https://127.0.0.1:19543/proxy" >"$tmpd/proxy.out"
grep -Fxq 'coroutine http ok' "$tmpd/proxy.out"
echo "TLS HTTP proxy demo ok"
