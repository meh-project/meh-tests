#!/bin/sh
# Controlled OpenSSL TLS 1.2 and TLS 1.3 interoperability in both directions.
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:?usage: sec3_openssl_interop_test.sh COMPILER}
runtime_args=${MEH_TEST_RUNTIME_ARGS:-}
tmpd=$(mktemp -d)
server_pid=0
. "$test_root/security/sec3_supervisor.sh"

cleanup()
{
	status=$?
	sec3_stop "$server_pid"
	if [ "$status" -eq 0 ]; then rm -rf "$tmpd"; else echo "OpenSSL interoperability diagnostics retained: $tmpd" >&2; fi
	exit "$status"
}
trap cleanup EXIT HUP INT TERM

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmpd/key.pem" -out "$tmpd/cert.pem" \
	-days 1 -subj '/CN=localhost' -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' >/dev/null 2>&1
openssl x509 -in "$tmpd/cert.pem" -outform DER -out "$tmpd/cert.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/key.pem" -outform DER -out "$tmpd/key.der"
for fixture in tls_client_fixture tls_server_fixture; do
	MEH_CACHE_DIR="$tmpd/cache" "$compiler" build --stdlib "$root/stdlib" $runtime_args \
		"$test_root/toolchain/$fixture.meh" -o "$tmpd/$fixture" --force >"$tmpd/build-$fixture.log" 2>&1
done

for version in tls1_2 tls1_3; do
	client_groups=""
	if [ "$version" = tls1_3 ]; then client_groups="-groups X25519"; fi
	port=$(sec3_free_port)
	openssl s_server -accept "$port" -cert "$tmpd/cert.pem" -key "$tmpd/key.pem" \
		-"$version" -quiet >"$tmpd/openssl-server-$version.out" 2>"$tmpd/openssl-server-$version.err" &
	server_pid=$!
	sec3_wait_tcp "$server_pid" "$port" "$tmpd/openssl-server-$version.err"
	MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost MEH_TLS_SERVER_PORT="$port" MEH_TLS_TIMEOUT=5 MEHPROCS=1 \
		"$tmpd/tls_client_fixture" >"$tmpd/meh-client-$version.out" 2>"$tmpd/meh-client-$version.err"
	sec3_stop "$server_pid"
	server_pid=0
	echo "Meh client -> OpenSSL $version ok"

	port=$(sec3_free_port)
	ready="$tmpd/meh-server-$version.ready"
	MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" MEH_TLS_SERVER_PORT="$port" \
		MEH_TLS_READY_FILE="$ready" MEHPROCS=1 "$tmpd/tls_server_fixture" \
		>"$tmpd/meh-server-$version.out" 2>"$tmpd/meh-server-$version.err" &
	server_pid=$!
	sec3_wait_ready "$server_pid" "$ready" "$tmpd/meh-server-$version.err"
	openssl s_client -connect "127.0.0.1:$SEC3_READY_PORT" -"$version" -CAfile "$tmpd/cert.pem" \
		-servername localhost -verify_return_error $client_groups </dev/null >"$tmpd/openssl-client-$version.out" 2>"$tmpd/openssl-client-$version.err"
	wait "$server_pid"
	server_pid=0
	echo "OpenSSL client -> Meh $version ok"
done
