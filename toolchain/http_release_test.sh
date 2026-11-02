#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
seed=${1:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/mehc}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/meh-http-release.XXXXXX")
server_pid=0

cleanup()
{
	if [ "$server_pid" -ne 0 ]; then
		kill "$server_pid" 2>/dev/null || true
		wait "$server_pid" 2>/dev/null || true
	fi
	rm -rf "$tmp"
}
trap cleanup EXIT HUP INT TERM

fail()
{
	echo "http_release_test: $*" >&2
	exit 1
}

[ -x "$seed" ] || fail "stage-1 compiler not found: $seed"
. "$root/scripts/bootstrap-lib.sh"
seed_args=$(meh_compiler_build_args "$seed")

MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	MEH_CACHE_DIR="$tmp/seed-cache" "$seed" build $seed_args "$root/mehc" \
		--stdlib "$root/stdlib" -o "$tmp/mehc" --force >/dev/null || fail "could not build self-hosted compiler"
mehc="$tmp/mehc"

# The C++ seed produces the bootstrap command subset. Build once more when a
# release check needs commands that are implemented by the full compiler.
if ! "$mehc" tool list | grep -q '^toolchain.aarch64-linux-musl'; then
	env -u MEH_RUNTIME -u MEH_RUNTIME_LIB  \
		MEH_CACHE_DIR="$tmp/full-cache" "$mehc" build --static-runtime --static-stdlib "$root/mehc" \
			-o "$tmp/mehc-full" --force >/dev/null || fail "could not build complete self-hosted compiler"
	mehc="$tmp/mehc-full"
fi

for module in "$root"/stdlib/http/*.meh "$root"/stdlib/tls/*.meh; do
	MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
		MEH_CACHE_DIR="$tmp/seed-module-cache" "$seed" check "$module" >/dev/null \
		|| fail "stage-1 module check failed: ${module#$root/}"
	env -u MEH_RUNTIME -u MEH_RUNTIME_LIB  \
		MEH_CACHE_DIR="$tmp/self-module-cache" "$mehc" check --stdlib "$root/stdlib" "$module" >/dev/null \
		|| fail "self-hosted module check failed: ${module#$root/}"
done

for fixture in http_stream http_router http2pkg; do
	env -u MEH_RUNTIME -u MEH_RUNTIME_LIB  \
		MEH_CACHE_DIR="$tmp/$fixture-cache" "$mehc" test --static-runtime --static-stdlib \
			--stdlib "$root/stdlib" "$root/tests/toolchain/$fixture.meh" >/dev/null \
		|| fail "self-hosted fixture failed: $fixture"
done

env -u MEH_RUNTIME -u MEH_RUNTIME_LIB  \
	MEH_CACHE_DIR="$tmp/helper-cache" "$mehc" build --static-runtime --static-stdlib "$root/tests/meh-test" \
		--stdlib "$root/stdlib" -o "$tmp/meh-test" --force >/dev/null || fail "could not build local HTTP fixture"
env -u MEH_RUNTIME -u MEH_RUNTIME_LIB  \
	MEH_CACHE_DIR="$tmp/local-cache" "$mehc" build --static-runtime --static-stdlib "$root/tests/toolchain/http_local.meh" \
		--stdlib "$root/stdlib" -o "$tmp/http-local" --force >/dev/null || fail "could not build local HTTP test"

port=$((19000 + $$ % 1000))
"$tmp/meh-test" http-server "$port" >"$tmp/http-server.log" 2>&1 &
server_pid=$!
sleep 1
MEH_HTTP_BASE="http://127.0.0.1:$port" "$tmp/http-local" || fail "local HTTP framing test failed"
kill "$server_pid" 2>/dev/null || true
wait "$server_pid" 2>/dev/null || true
server_pid=0

"$root/tests/toolchain/http_download_test.sh" "$mehc"
"$test_root/toolchain/http_connect_proxy_test.sh" "$mehc"
"$test_root/toolchain/http2_tls_interop_test.sh" "$mehc"
"$test_root/toolchain/tls_http_proxy_demo_test.sh" "$mehc"
"$root/tests/toolchain/tls_pem_parse_test.sh" "$mehc"
if [ "${MEH_ALLOW_NETWORK_TESTS:-}" = "1" ]; then
	"$test_root/toolchain/tls_timing_test.sh" "$mehc"
	"$test_root/toolchain/tls_public_hosts_test.sh" "$mehc"
else
	echo "public HTTPS and TLS timing checks: skipped (set MEH_ALLOW_NETWORK_TESTS=1)"
fi

if [ "${MEH_ALLOW_NETWORK_TESTS:-}" = "1" ]; then
	env -u MEH_RUNTIME -u MEH_RUNTIME_LIB  \
		MEH_CACHE_DIR="$tmp/remote-cache" "$mehc" build --static-runtime --static-stdlib "$test_root/toolchain/http_remote.meh" \
			--stdlib "$root/stdlib" -o "$tmp/http-remote" --force >/dev/null || fail "could not build remote HTTP smoke test"
	MEH_ALLOW_NETWORK_TESTS=1 "$tmp/http-remote"
fi

echo "HTTP/TLS self-hosted release gate: ok"
