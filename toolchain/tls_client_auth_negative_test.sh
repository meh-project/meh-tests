#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc}
runtime_args=${MEH_TEST_RUNTIME_ARGS:-}
tmpd=$(mktemp -d)
server_pid=0
cleanup()
{
	if [ "$server_pid" -ne 0 ]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
	rm -rf "$tmpd"
}
trap cleanup EXIT

cat >"$tmpd/server.ext" <<'EOF'
subjectAltName=DNS:localhost,IP:127.0.0.1
extendedKeyUsage=serverAuth
EOF
cat >"$tmpd/client.ext" <<'EOF'
extendedKeyUsage=clientAuth
keyUsage=digitalSignature
EOF
cat >"$tmpd/server-purpose.ext" <<'EOF'
extendedKeyUsage=serverAuth
keyUsage=digitalSignature
EOF
cat >"$tmpd/intermediate.ext" <<'EOF'
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign,cRLSign
EOF

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmpd/ca-key.pem" -out "$tmpd/ca.pem" -days 2 -subj '/CN=Meh Client CA' >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "$tmpd/server-key.pem" -out "$tmpd/server.csr" -subj '/CN=localhost' >/dev/null 2>&1
openssl x509 -req -in "$tmpd/server.csr" -CA "$tmpd/ca.pem" -CAkey "$tmpd/ca-key.pem" -CAcreateserial -out "$tmpd/server.pem" -days 2 -extfile "$tmpd/server.ext" >/dev/null 2>&1

openssl req -newkey rsa:2048 -nodes -keyout "$tmpd/trusted-key.pem" -out "$tmpd/trusted.csr" -subj '/CN=trusted-client' >/dev/null 2>&1
openssl x509 -req -in "$tmpd/trusted.csr" -CA "$tmpd/ca.pem" -CAkey "$tmpd/ca-key.pem" -CAserial "$tmpd/ca.srl" -out "$tmpd/trusted.pem" -days 2 -extfile "$tmpd/client.ext" >/dev/null 2>&1

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmpd/untrusted-ca-key.pem" -out "$tmpd/untrusted-ca.pem" -days 2 -subj '/CN=Untrusted Client CA' >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "$tmpd/untrusted-key.pem" -out "$tmpd/untrusted.csr" -subj '/CN=untrusted-client' >/dev/null 2>&1
openssl x509 -req -in "$tmpd/untrusted.csr" -CA "$tmpd/untrusted-ca.pem" -CAkey "$tmpd/untrusted-ca-key.pem" -CAcreateserial -out "$tmpd/untrusted.pem" -days 2 -extfile "$tmpd/client.ext" >/dev/null 2>&1

openssl req -newkey rsa:2048 -nodes -keyout "$tmpd/expired-key.pem" -out "$tmpd/expired.csr" -subj '/CN=expired-client' >/dev/null 2>&1
openssl x509 -req -in "$tmpd/expired.csr" -CA "$tmpd/ca.pem" -CAkey "$tmpd/ca-key.pem" -CAserial "$tmpd/ca.srl" -out "$tmpd/expired.pem" -days 0 -extfile "$tmpd/client.ext" >/dev/null 2>&1

openssl req -newkey rsa:2048 -nodes -keyout "$tmpd/purpose-key.pem" -out "$tmpd/purpose.csr" -subj '/CN=wrong-purpose-client' >/dev/null 2>&1
openssl x509 -req -in "$tmpd/purpose.csr" -CA "$tmpd/ca.pem" -CAkey "$tmpd/ca-key.pem" -CAserial "$tmpd/ca.srl" -out "$tmpd/purpose.pem" -days 2 -extfile "$tmpd/server-purpose.ext" >/dev/null 2>&1

openssl req -newkey rsa:2048 -nodes -keyout "$tmpd/intermediate-key.pem" -out "$tmpd/intermediate.csr" -subj '/CN=Client Intermediate' >/dev/null 2>&1
openssl x509 -req -in "$tmpd/intermediate.csr" -CA "$tmpd/ca.pem" -CAkey "$tmpd/ca-key.pem" -CAserial "$tmpd/ca.srl" -out "$tmpd/intermediate.pem" -days 2 -extfile "$tmpd/intermediate.ext" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "$tmpd/chain-key.pem" -out "$tmpd/chain.csr" -subj '/CN=incomplete-chain-client' >/dev/null 2>&1
openssl x509 -req -in "$tmpd/chain.csr" -CA "$tmpd/intermediate.pem" -CAkey "$tmpd/intermediate-key.pem" -CAcreateserial -out "$tmpd/chain.pem" -days 2 -extfile "$tmpd/client.ext" >/dev/null 2>&1

openssl x509 -in "$tmpd/server.pem" -outform DER -out "$tmpd/server.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/server-key.pem" -outform DER -out "$tmpd/server-key.der"
openssl x509 -in "$tmpd/ca.pem" -outform DER -out "$tmpd/ca.der"

for name in trusted untrusted expired purpose chain
do
	openssl x509 -in "$tmpd/$name.pem" -outform DER -out "$tmpd/$name.der"
	openssl pkcs8 -topk8 -nocrypt -in "$tmpd/${name}-key.pem" -outform DER -out "$tmpd/$name-key.der"
done

MEH_CACHE_DIR="$tmpd/cache"  MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" "$compiler" build --stdlib "$root/stdlib" $runtime_args "$test_root/toolchain/tls_client_auth_server.meh" -o "$tmpd/server" --force >/dev/null
MEH_CACHE_DIR="$tmpd/cache"  MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" "$compiler" build --stdlib "$root/stdlib" $runtime_args "$test_root/toolchain/tls_client_auth_client.meh" -o "$tmpd/client" --force >/dev/null

run_rejected_case()
{
	name=$1
	port=$2
	host=$3
	cert=$4
	key=$5
	MEH_TLS_CERT_DER="$tmpd/server.der" MEH_TLS_KEY_DER="$tmpd/server-key.der" MEH_TLS_CLIENT_CA_DER="$tmpd/ca.der" MEH_TLS_SERVER_PORT="$port" MEHPROCS=1 "$tmpd/server" >"$tmpd/server-$name.out" 2>"$tmpd/server-$name.err" &
	server_pid=$!
	sleep 1
	client_status=0
	MEH_TLS_CA_DER="$tmpd/ca.der" MEH_TLS_CLIENT_CERT_DER="$tmpd/$cert.der" MEH_TLS_CLIENT_KEY_DER="$tmpd/$key-key.der" MEH_TLS_HOST="$host" MEH_TLS_SERVER_PORT="$port" MEHPROCS=1 "$tmpd/client" >"$tmpd/client-$name.out" 2>"$tmpd/client-$name.err" || client_status=$?
	kill "$server_pid" 2>/dev/null || true
	wait "$server_pid" 2>/dev/null || true
	server_pid=0
	if [ "$client_status" -eq 0 ] || rg -q 'client authentication ok' "$tmpd/server-$name.out"; then
		echo "client authentication accepted $name" >&2
		exit 1
	fi
	echo "tls client authentication rejected $name"
}

run_rejected_case untrusted 19720 localhost untrusted untrusted
run_rejected_case expired 19721 localhost expired expired
run_rejected_case wrong-purpose 19722 localhost purpose purpose
run_rejected_case wrong-chain 19723 localhost chain chain
run_rejected_case hostname-mismatch 19724 wrong.local trusted trusted
