#!/bin/sh
# Light BSD release gate. Runs compile-and-run language checks, local TLS
# client/server interoperability, a benchmark and an HTTPS fetch. The compiler
# and the stage-1 seed must already be built; the QEMU preflight builds them.
#
#   tests/toolchain/bsd_smoke_test.sh [SELF_HOSTED_COMPILER]
#
# Set MEH_BSD_FETCH=0 to skip the public HTTPS fetch, and MEH_BSD_SKIP_LANG=1 to
# skip the language core suite. The fetch skips itself when the guest has no
# outbound network.
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH_BSD_COMPILER:-$root/build/mehc-selfhost}}
seed=${MEH_STAGE1:-${MEH_BOOTSTRAP_ROOT:-$root/../meh-bootstrap}/build/standalone-v0/mehc}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/meh-bsd-smoke.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

fail()
{
	echo "bsd smoke: $*" >&2
	exit 1
}

run_script()
{
	if [ -x "$1" ]; then
		"$@"
	else
		sh "$@"
	fi
}

[ -x "$compiler" ] || fail "self-hosted compiler not found: $compiler"
[ -x "$seed" ] || fail "stage-1 compiler not found: $seed"

# The language suite builds every fixture with both the stage-1 C++ compiler
# and the self-hosted compiler, exercising the C++ and Meh-native runtimes.
export MEH_CACHE_DIR="$tmp/cache"
export MEH_LANG_SELF="$compiler"
export MEH_STAGE1="$seed"

echo "== bsd smoke: language core =="
if [ "${MEH_BSD_SKIP_LANG:-0}" != "1" ]; then
	run_script "$root/tests/lang/run.sh" core || fail "language core suite failed"
fi

echo "== bsd smoke: syscall metadata =="
run_script "$root/tests/toolchain/syscall_metadata_test.sh" "$compiler" || fail "syscall metadata failed"

echo "== bsd smoke: local TLS interoperability =="
for test in tls_ecdsa_client_test tls_ed25519_client_test tls_client_auth_test
do
	run_script "$test_root/toolchain/$test.sh" "$compiler" || fail "$test failed"
done
if command -v curl >/dev/null 2>&1; then
	run_script "$test_root/toolchain/http2_tls_interop_test.sh" "$compiler" || fail "http2_tls_interop_test failed"
else
	echo "bsd smoke: http2 interop skipped (curl unavailable)"
fi

echo "== bsd smoke: cross-architecture objects =="
llvm_prefix=${MEH_LLVM_PREFIX:-}
for target in freebsd/x86_64 freebsd/arm64
do
	"$compiler" emit-ir --stdlib "$root/stdlib" --runtime full --target "$target" "$root/tests/toolchain/platformpkg.meh" \
		--stdlib "$root/stdlib" -o "$tmp/target.ll" --force >/dev/null || fail "emit-ir failed for $target"
	if [ -n "$llvm_prefix" ] && [ -x "$llvm_prefix/bin/llc" ]; then
		"$llvm_prefix/bin/llc" -filetype=obj "$tmp/target.ll" -o "$tmp/target.o" || fail "llc failed for $target"
	elif command -v llc >/dev/null 2>&1; then
		llc -filetype=obj "$tmp/target.ll" -o "$tmp/target.o" || fail "llc failed for $target"
	else
		fail "llc not found for $target"
	fi
	echo "bsd smoke: object emission ok for $target"
done

echo "== bsd smoke: benchmark =="
MEH_CACHE_DIR="$tmp/cache" "$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/bsd_bench.meh" \
	--stdlib "$root/stdlib" -o "$tmp/bench" --force >/dev/null || fail "could not build the benchmark"
"$tmp/bench" || fail "benchmark failed"

echo "== bsd smoke: public HTTPS fetch =="
if [ "${MEH_BSD_FETCH:-1}" = "1" ]; then
	MEH_CACHE_DIR="$tmp/cache" "$compiler" build --stdlib "$root/stdlib" "$test_root/toolchain/bsd_https_fetch.meh" \
		--stdlib "$root/stdlib" -o "$tmp/fetch" --force >/dev/null || fail "could not build the HTTPS fetch"
	set +e
	MEHPROCS=1 "$tmp/fetch"
	status=$?
	set -e
	if [ "$status" -eq 2 ]; then
		echo "bsd smoke: public HTTPS fetch skipped (no network)"
	elif [ "$status" -ne 0 ]; then
		fail "public HTTPS fetch failed"
	fi
else
	echo "bsd smoke: public HTTPS fetch disabled"
fi

echo "bsd smoke: ok"
