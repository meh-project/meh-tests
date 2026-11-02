#!/bin/sh
# Check profile orchestration with stub acceptance and compiler entry points.
set -eu
checkout=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/meh-matrix.XXXXXX")
trap 'rm -rf "$work"' EXIT HUP INT TERM
mkdir -p "$work/test checkout/security" "$work/test checkout/wycheproof" \
	"$work/compiler checkout/mehc" "$work/compiler checkout/stdlib"
cat >"$work/compiler checkout/stub compiler" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$MEH_MATRIX_LOG"
STUB
cat >"$work/test checkout/security/sec3_acceptance.sh" <<'STUB'
#!/bin/sh
set -eu
[ "$MEH_TEST_RUNTIME_ARGS" = '--runtime full' ]
[ "$MEH_SEC3_PROFILE" = "-$MEH_EXPECTED_OPT" ]
[ "$MEH_SEC3_BOOTSTRAP_ARGS" = "-$MEH_EXPECTED_OPT" ]
[ "$MEH_SEC3_SELFHOST_ARGS" = '--opt size' ]
[ -d "$MEH_COMPILER_ROOT/stdlib" ]
[ -d "$MEH_TEST_ROOT/wycheproof" ]
"$1" "$MEH_SEC3_BOOTSTRAP_ARGS"
"$2" "$MEH_SEC3_SELFHOST_ARGS"
mkdir "$3"
STUB
chmod +x "$work/compiler checkout/stub compiler" "$work/test checkout/security/sec3_acceptance.sh"
export MEH_TEST_ROOT="$work/test checkout" MEH_COMPILER_ROOT="$work/compiler checkout"
export MEH_TEST_RUNTIME_ARGS='--runtime full' MEH_SEC3_PROFILES=s MEH_EXPECTED_OPT=Os
export MEH_MATRIX_LOG="$work/commands"
(cd /; sh "$checkout/security/sec3_matrix.sh" "$work/compiler checkout/stub compiler" "$work/compiler checkout/stub compiler" "$work/report directory")
[ -f "$work/report directory/completed.txt" ]
[ -d "$work/report directory/Os" ]
printf '%s\n' '-Os' '--opt size' >"$work/expected"
cmp "$work/expected" "$MEH_MATRIX_LOG"
echo 'SEC-3 profile orchestration: ok'
