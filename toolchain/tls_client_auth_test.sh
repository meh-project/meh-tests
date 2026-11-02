#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc}
runtime_args=${MEH_TEST_RUNTIME_ARGS:-}
tmpd=$(mktemp -d)
server_pid=0
. "$test_root/security/sec3_supervisor.sh"
cleanup() { sec3_stop "$server_pid"; rm -rf "$tmpd"; }
trap cleanup EXIT

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmpd/ca-key.pem" -out "$tmpd/ca.pem" -days 1 -subj '/CN=Meh Client CA' >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "$tmpd/server-key.pem" -out "$tmpd/server.csr" -subj '/CN=localhost' >/dev/null 2>&1
openssl x509 -req -in "$tmpd/server.csr" -CA "$tmpd/ca.pem" -CAkey "$tmpd/ca-key.pem" -CAcreateserial -out "$tmpd/server.pem" -days 1 -extfile /dev/stdin <<'EOF' >/dev/null 2>&1
subjectAltName=DNS:localhost,IP:127.0.0.1
extendedKeyUsage=serverAuth
EOF
make_client_certificate()
{
	algorithm=$1
	case "$algorithm" in
		rsa)
			openssl req -newkey rsa:2048 -nodes -keyout "$tmpd/client-rsa-key.pem" -out "$tmpd/client-rsa.csr" -subj '/CN=meh-client-rsa' >/dev/null 2>&1
			key_path="$tmpd/client-rsa-key.pem"
			csr_path="$tmpd/client-rsa.csr"
			cert_path="$tmpd/client-rsa.pem"
			;;
		ecdsa)
			openssl ecparam -name prime256v1 -genkey -noout -out "$tmpd/client-ecdsa-key.pem"
			openssl req -new -key "$tmpd/client-ecdsa-key.pem" -out "$tmpd/client-ecdsa.csr" -subj '/CN=meh-client-ecdsa' >/dev/null 2>&1
			key_path="$tmpd/client-ecdsa-key.pem"
			csr_path="$tmpd/client-ecdsa.csr"
			cert_path="$tmpd/client-ecdsa.pem"
			;;
		ed25519)
			openssl genpkey -algorithm ED25519 -out "$tmpd/client-ed25519-key.pem"
			openssl req -new -key "$tmpd/client-ed25519-key.pem" -out "$tmpd/client-ed25519.csr" -subj '/CN=meh-client-ed25519' >/dev/null 2>&1
			key_path="$tmpd/client-ed25519-key.pem"
			csr_path="$tmpd/client-ed25519.csr"
			cert_path="$tmpd/client-ed25519.pem"
			;;
		*)
			echo "unknown client certificate algorithm: $algorithm" >&2
			exit 1
			;;
	esac
	openssl x509 -req -in "$csr_path" -CA "$tmpd/ca.pem" -CAkey "$tmpd/ca-key.pem" -CAserial "$tmpd/ca.srl" -out "$cert_path" -days 1 -extfile /dev/stdin <<'EOF' >/dev/null 2>&1
extendedKeyUsage=clientAuth
keyUsage=digitalSignature
EOF
	openssl x509 -in "$cert_path" -outform DER -out "$tmpd/client-$algorithm.der"
	openssl pkcs8 -topk8 -nocrypt -in "$key_path" -outform DER -out "$tmpd/client-$algorithm-key.der"
}

make_client_certificate rsa
make_client_certificate ecdsa
make_client_certificate ed25519
openssl x509 -in "$tmpd/server.pem" -outform DER -out "$tmpd/server.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/server-key.pem" -outform DER -out "$tmpd/server-key.der"
openssl x509 -in "$tmpd/ca.pem" -outform DER -out "$tmpd/ca.der"

MEH_CACHE_DIR="$tmpd/cache"  MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" "$compiler" build --stdlib "$root/stdlib" $runtime_args "$test_root/toolchain/tls_client_auth_server.meh" -o "$tmpd/server" --force >/dev/null
MEH_CACHE_DIR="$tmpd/cache"  MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" "$compiler" build --stdlib "$root/stdlib" $runtime_args "$test_root/toolchain/tls_client_auth_client.meh" -o "$tmpd/client" --force >/dev/null

run_client_auth_case_once()
{
	algorithm=$1
	port=$(sec3_free_port)
	ready="$tmpd/ready-$algorithm"
	rm -f "$ready"
	MEH_TLS_CERT_DER="$tmpd/server.der" MEH_TLS_KEY_DER="$tmpd/server-key.der" MEH_TLS_CLIENT_CA_DER="$tmpd/ca.der" MEH_TLS_SERVER_PORT="$port" MEH_TLS_READY_FILE="$ready" MEH_TLS_TIMEOUT=20 MEHPROCS=1 "$tmpd/server" >"$tmpd/server-$algorithm.out" 2>"$tmpd/server-$algorithm.err" &
	server_pid=$!
	sec3_wait_ready "$server_pid" "$ready" "$tmpd/server-$algorithm.err"
	if [ "$SEC3_READY_PORT" != "$port" ] || ! MEH_TLS_CA_DER="$tmpd/ca.der" MEH_TLS_CLIENT_CERT_DER="$tmpd/client-$algorithm.der" MEH_TLS_CLIENT_KEY_DER="$tmpd/client-$algorithm-key.der" MEH_TLS_SERVER_PORT="$port" MEH_TLS_TIMEOUT=20 MEHPROCS=1 "$tmpd/client" >"$tmpd/client-$algorithm.out" 2>"$tmpd/client-$algorithm.err"; then sec3_stop "$server_pid"; server_pid=0; return 1; fi
	if ! wait "$server_pid"; then server_pid=0; return 1; fi
	server_pid=0
	grep -q 'client authentication ok' "$tmpd/server-$algorithm.out"
	grep -q 'client authentication client ok' "$tmpd/client-$algorithm.out"
}

run_client_auth_case() { attempt=1; while [ "$attempt" -le 3 ]; do if run_client_auth_case_once "$1"; then echo "tls client authentication $1 ok"; return 0; fi; attempt=$((attempt + 1)); done; return 1; }

run_client_auth_case rsa
run_client_auth_case ecdsa
run_client_auth_case ed25519

MEH_TLS_CERT_DER="$tmpd/server.der" MEH_TLS_KEY_DER="$tmpd/server-key.der" MEH_TLS_CLIENT_CA_DER="$tmpd/ca.der" MEH_TLS_CLIENT_AUTH=request MEH_TLS_SERVER_PORT=19673 MEHPROCS=1 "$tmpd/server" >"$tmpd/server-refusal.out" 2>"$tmpd/server-refusal.err" &
server_pid=$!
sleep 1
MEH_TLS_CA_DER="$tmpd/ca.der" MEH_TLS_NO_CLIENT_CERT=1 MEH_TLS_SERVER_PORT=19673 MEHPROCS=1 "$tmpd/client" >"$tmpd/client-refusal.out" 2>"$tmpd/client-refusal.err"
wait "$server_pid"; server_pid=0
grep -q 'client authentication ok' "$tmpd/server-refusal.out"
grep -q 'client authentication client ok' "$tmpd/client-refusal.out"
echo "tls post-handshake client authentication refusal ok"
