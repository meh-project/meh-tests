#!/bin/sh
# Cross-compile the BSD smoke fixture and lower it to objects for both targets.
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
compiler=${1:-${MEH_BSD_COMPILER:-$root/build/mehc-selfhost}}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/meh-bsd-objects.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

fail()
{
	echo "bsd smoke: $*" >&2
	exit 1
}

[ -x "$compiler" ] || fail "self-hosted compiler not found: $compiler"
# Respect an enclosing suite's cache, but isolate standalone invocations.
export MEH_CACHE_DIR="${MEH_CACHE_DIR:-$tmp/cache}"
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

echo 'bsd object emission: ok'
