#!/bin/sh
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
MEH=${1:-$ROOT/mehc/mehc}
MODE=${2:-asan}
[ -x "$MEH" ] || { echo "error: mehc not found at $MEH" >&2; exit 1; }
case $MODE in
	asan) SANITISER=--asan ;;
	plain) SANITISER= ;;
	*) echo "usage: $0 COMPILER [asan|plain]" >&2; exit 2 ;;
esac
WORK=$(mktemp -d "${TMPDIR:-/tmp}/meh-parser-fuzz.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

# The fixture is deterministic, but exercises malformed and truncated inputs
# under ASan so it is suitable for repeatable CI and future corpus expansion.
MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$ROOT/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" \
	MEH_CACHE_DIR="$WORK/cache" "$MEH" build --stdlib "$root/stdlib" "$test_root/security/parser_fuzz.meh" \
	-o "$WORK/parser-fuzz" --force $SANITISER ${MEH_TEST_RUNTIME_ARGS:-} >/dev/null
ASAN_OPTIONS=detect_leaks=0  \
	MEH_RUNTIME="${MEH_BOOTSTRAP_ROOT:-$ROOT/../meh-bootstrap}/v0/runtime/meh_runtime.cpp" "$WORK/parser-fuzz"
