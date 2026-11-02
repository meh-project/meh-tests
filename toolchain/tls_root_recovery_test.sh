#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc}}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/meh-tls-roots.XXXXXX")
server_pid=0
. "$test_root/security/sec3_supervisor.sh"

cleanup()
{
	status=$?
	sec3_stop "$server_pid"
	if [ "$status" -eq 0 ]; then rm -rf "$tmp"; else echo "TLS root recovery diagnostics retained: $tmp" >&2; fi
	exit "$status"
}
trap cleanup EXIT HUP INT TERM

fail()
{
	echo "tls_root_recovery: $*" >&2
	exit 1
}

[ -x "$compiler" ] || fail "compiler not found: $compiler"
timeout=$(command -v gtimeout || command -v timeout || true)
[ -n "$timeout" ] || fail "timeout command not found"

make_key()
{
	case "$1" in
		rsa) openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$2" >/dev/null 2>&1 ;;
		ecdsa) openssl ecparam -name prime256v1 -genkey -noout -out "$2" >/dev/null 2>&1 ;;
		p384) openssl ecparam -name secp384r1 -genkey -noout -out "$2" >/dev/null 2>&1 ;;
		p521) openssl ecparam -name secp521r1 -genkey -noout -out "$2" >/dev/null 2>&1 ;;
		*) return 1 ;;
	esac
}

run_chain()
{
	algorithm=$1
	trust_format=$2
	digest=$3
	chain="$tmp/$algorithm"
	mkdir "$chain"
	make_key "$algorithm" "$chain/root-key.pem" || fail "could not create $algorithm root key"
	openssl req -x509 -new -key "$chain/root-key.pem" -out "$chain/root.pem" -days 1 \
		-subj '/CN=Meh TLS Root' -addext 'basicConstraints=critical,CA:TRUE' \
		-addext 'keyUsage=critical,keyCertSign' -sha"$digest" >/dev/null 2>&1 \
		|| fail "could not create $algorithm root certificate"
	make_key "$algorithm" "$chain/intermediate-key.pem" || fail "could not create $algorithm intermediate key"
	openssl req -new -key "$chain/intermediate-key.pem" -out "$chain/intermediate.csr" \
		-subj '/CN=Meh TLS Intermediate' >/dev/null 2>&1 \
		|| fail "could not create $algorithm intermediate certificate request"
	printf '%s\n' 'basicConstraints=critical,CA:TRUE,pathlen:0' \
		'keyUsage=critical,keyCertSign,cRLSign' 'subjectKeyIdentifier=hash' \
		'authorityKeyIdentifier=keyid,issuer' >"$chain/intermediate.ext"
	openssl x509 -req -in "$chain/intermediate.csr" -CA "$chain/root.pem" \
		-CAkey "$chain/root-key.pem" -CAcreateserial -out "$chain/intermediate.pem" \
		-days 1 -sha"$digest" -extfile "$chain/intermediate.ext" >/dev/null 2>&1 \
		|| fail "could not sign $algorithm intermediate certificate"
	make_key "$algorithm" "$chain/leaf-key.pem" || fail "could not create $algorithm leaf key"
	openssl req -new -key "$chain/leaf-key.pem" -out "$chain/leaf.csr" -subj '/CN=localhost' >/dev/null 2>&1 \
		|| fail "could not create $algorithm leaf certificate request"
	printf '%s\n' 'basicConstraints=critical,CA:FALSE' \
		'keyUsage=critical,digitalSignature,keyEncipherment' \
		'extendedKeyUsage=serverAuth' 'subjectAltName=DNS:localhost' \
		'subjectKeyIdentifier=hash' 'authorityKeyIdentifier=keyid,issuer' >"$chain/leaf.ext"
	openssl x509 -req -in "$chain/leaf.csr" -CA "$chain/intermediate.pem" \
		-CAkey "$chain/intermediate-key.pem" -CAcreateserial -out "$chain/leaf.pem" \
		-days 1 -sha"$digest" -extfile "$chain/leaf.ext" >/dev/null 2>&1 \
		|| fail "could not sign $algorithm leaf certificate"
	if [ "$trust_format" = der ]; then
		openssl x509 -in "$chain/root.pem" -outform DER -out "$chain/root.der" \
			|| fail "could not encode $algorithm root certificate"
	fi

	port=$(sec3_free_port) || fail "could not allocate TLS port"
	openssl s_server -accept "$port" -cert "$chain/leaf.pem" -key "$chain/leaf-key.pem" \
		-cert_chain "$chain/intermediate.pem" -tls1_3 -groups X25519 -quiet \
		>"$chain/server.log" 2>&1 &
	server_pid=$!
	sec3_wait_tcp "$server_pid" "$port" "$chain/server.log" || fail "TLS server did not start"
	if [ "$trust_format" = der ]; then
		MEH_TLS_CA_DER="$chain/root.der" MEH_TLS_HOST=localhost MEH_TLS_SERVER_PORT="$port" \
			MEH_TLS_TIMEOUT=5 MEHPROCS=1 "$timeout" -k 2 20 "$tmp/client" >"$chain/client.log" 2>&1 || {
			cat "$chain/client.log" >&2
			fail "$algorithm DER TLS handshake did not complete"
		}
	else
		MEH_TLS_CA_PEM="$chain/root.pem" MEH_TLS_HOST=localhost MEH_TLS_SERVER_PORT="$port" \
			MEH_TLS_TIMEOUT=5 MEHPROCS=1 "$timeout" -k 2 20 "$tmp/client" >"$chain/client.log" 2>&1 || {
			cat "$chain/client.log" >&2
			fail "$algorithm PEM TLS handshake did not complete"
		}
	fi
	sec3_stop "$server_pid"
	server_pid=0
}

if ! MEH_CACHE_DIR="$tmp/cache" "$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/tls_client_fixture.meh" \
	--stdlib "$root/stdlib" -o "$tmp/client" --force >"$tmp/client-build.log" 2>&1
then
	cat "$tmp/client-build.log" >&2
	fail "could not build TLS client fixture"
fi

run_chain rsa der 256
run_chain ecdsa pem 256
run_chain p384 pem 384
run_chain p521 pem 512
echo "TLS root recovery: ok"
