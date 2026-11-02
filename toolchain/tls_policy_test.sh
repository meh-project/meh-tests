#!/bin/bash
set -euo pipefail
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-$root/mehc/mehc}
tmpd=$(mktemp -d)
peer_pid=0
cleanup()
{
	local rc=$?
	if (( peer_pid != 0 )); then kill "$peer_pid" 2>/dev/null || true; wait "$peer_pid" 2>/dev/null || true; fi
	if (( rc != 0 )); then
		for log in "$tmpd"/*.log; do [[ ! -f "$log" ]] || tail -60 "$log"; done
	fi
	rm -rf "$tmpd"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
bound=$(command -v gtimeout || command -v timeout)

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmpd/key.pem" \
	-out "$tmpd/cert.pem" -days 1 -subj /CN=localhost \
	-addext subjectAltName=DNS:localhost >/dev/null 2>&1
openssl x509 -in "$tmpd/cert.pem" -outform DER -out "$tmpd/cert.der"
openssl pkcs8 -topk8 -nocrypt -in "$tmpd/key.pem" -outform DER -out "$tmpd/key.der"
for fixture in tls_policy_server tls_client_fixture tls_bad_certificate; do
	MEH_CACHE_DIR="$tmpd/cache" "$compiler" build --stdlib "$root/stdlib" --runtime full \
		"$test_root/toolchain/$fixture.meh" -o "$tmpd/$fixture" >"$tmpd/build-$fixture.log" 2>&1
done
go build -o "$tmpd/peer" "$test_root/security/tls_policy_fixture.go"

ready()
{
	for (( attempt=0; attempt<150; attempt++ )); do
		if rg -q ready "$tmpd/peer.log"; then return; fi
		kill -0 "$peer_pid" 2>/dev/null || { echo 'fixture exited before readiness' >&2; return 1; }
		sleep 0.02
	done
	echo 'fixture readiness timed out' >&2; return 1
}

start_server()
{
	MEH_TLS_CERT_DER="$tmpd/cert.der" MEH_TLS_KEY_DER="$tmpd/key.der" \
		MEH_TLS_SERVER_PORT=19820 MEH_TLS_POLICY="$1" MEH_TLS_TIMEOUT="$2" \
		"$bound" -k 2 38 "$tmpd/tls_policy_server" >"$tmpd/peer.log" 2>&1 &
	peer_pid=$!
	ready
}

for policy in request require post; do
	start_server "$policy" 5
	"$bound" -k 2 8 openssl s_client -connect 127.0.0.1:19820 -tls1_2 \
		</dev/null >"$tmpd/client.log" 2>&1 && { echo 'TLS 1.2 unexpectedly authenticated' >&2; exit 1; }
	wait "$peer_pid"; peer_pid=0
	rg -q 'client authentication requires TLS 1.3' "$tmpd/peer.log"
	echo "TLS 1.2 $policy rejected"
done

start_server none 30
"$bound" -k 2 35 "$tmpd/peer" idle 19820
wait "$peer_pid"; peer_pid=0
rg -q rejected "$tmpd/peer.log"
echo 'default server handshake deadline enforced'
start_server none 1
"$bound" -k 2 4 "$tmpd/peer" trickle 19820
wait "$peer_pid"; peer_pid=0
echo 'trickling peer cannot restart handshake deadline'

for mode in alert version-alert sentinel0 sentinel1 bad-keyshare; do
	"$bound" -k 2 10 "$tmpd/peer" "$mode" 19821 >"$tmpd/peer.log" 2>&1 &
	peer_pid=$!
	ready
	MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost MEH_TLS_SERVER_PORT=19821 \
		"$bound" -k 2 6 "$tmpd/tls_bad_certificate" >"$tmpd/client.log" 2>&1
	wait "$peer_pid"; peer_pid=0
	rg -q 'rejected without reconnect' "$tmpd/peer.log"
	echo "TLS $mode rejected without reconnect"
done

# An actual TLS 1.2-only server negotiates on the original connection.
"$bound" -k 2 12 openssl s_server -accept 127.0.0.1:19822 -tls1_2 \
	-cert "$tmpd/cert.pem" -key "$tmpd/key.pem" -naccept 1 -quiet \
	>"$tmpd/peer.log" 2>&1 &
peer_pid=$!
sleep 0.3
MEH_TLS_CA_DER="$tmpd/cert.der" MEH_TLS_HOST=localhost MEH_TLS_SERVER_PORT=19822 \
	"$bound" -k 2 8 "$tmpd/tls_client_fixture" >"$tmpd/client.log" 2>&1
wait "$peer_pid"; peer_pid=0
echo 'TLS 1.2 negotiated successfully without reconnect'
