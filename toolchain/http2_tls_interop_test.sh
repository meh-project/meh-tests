#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc}
runtime_args=${MEH_TEST_RUNTIME_ARGS:-}
tmpd=$(mktemp -d)
server_pid=0
. "$test_root/security/sec3_supervisor.sh"

cleanup()
{
	status=$?
	sec3_stop "$server_pid"
	if [ "$status" -eq 0 ]; then rm -rf "$tmpd"; else echo "HTTP/2 diagnostics retained: $tmpd" >&2; fi
	exit "$status"
}
trap cleanup EXIT

openssl req -x509 -newkey rsa:2048 -nodes \
	-keyout "$tmpd/key.pem" -out "$tmpd/cert.pem" -days 1 \
	-subj '/CN=localhost' \
	-addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' >/dev/null 2>&1
openssl x509 -in "$tmpd/cert.pem" -outform DER -out "$tmpd/cert.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/key.pem" -outform DER -out "$tmpd/key.der"

MEH_CACHE_DIR="$tmpd/cache"  \
	"$compiler" build --stdlib "$root/stdlib" $runtime_args "$test_root/toolchain/tls_http_server_fixture.meh" \
	--stdlib "$root/stdlib" \
	-o "$tmpd/server" --force >/dev/null

run_case_once()
{
	protocol=$1
	clientOptions=$2
	output=$3
	version=$4
	port=$(sec3_free_port)
	label=$(printf '%s' "$protocol" | tr / _)
	ready="$tmpd/ready-$label"
	rm -f "$ready"
	MEH_TLS_DEBUG=true MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" \
		MEH_TLS_SERVER_PORT="$port" MEH_TLS_READY_FILE="$ready" MEH_TLS_ALPN="$protocol" MEH_TLS_TIMEOUT=20 \
		"$tmpd/server" >"$tmpd/server-$label.out" 2>"$tmpd/server-$label.err" &
	server_pid=$!
	sec3_wait_ready "$server_pid" "$ready" "$tmpd/server-$label.err"
	if [ "$SEC3_READY_PORT" != "$port" ]; then
		sec3_stop "$server_pid"
		server_pid=0
		return 1
	fi
	# shellcheck disable=SC2086
	curl_curves=
	if curl --help all 2>/dev/null | grep -q -- '--curves'; then curl_curves='--curves X25519'; fi
	# shellcheck disable=SC2086
	if ! curl --ipv4 $curl_curves $clientOptions -k --fail --silent --show-error \
		--max-time 8 --write-out '%{http_version}' "https://localhost:$SEC3_READY_PORT/" >"$output"; then
		sec3_stop "$server_pid"
		server_pid=0
		return 1
	fi
	grep -q "tls http ok$version$" "$output"
	sec3_stop "$server_pid"
	server_pid=0
}

run_case()
{
	attempt=1
	while [ "$attempt" -le 3 ]; do
		if run_case_once "$@"; then return 0; fi
		attempt=$((attempt + 1))
	done
	return 1
}

run_case h2 '--http2' "$tmpd/h2.out" 2
echo "HTTP/2 over TLS response ok"
run_case http/1.1 '--http1.1' "$tmpd/http1.out" 1.1
echo "HTTP/1.1 over TLS fallback response ok"
