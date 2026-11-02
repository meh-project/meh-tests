#!/bin/sh
# Execute the SEC-3 release matrix with isolated, profile-labelled evidence.
set -eu

if [ "$#" -ne 3 ]; then
	echo "usage: $0 BOOTSTRAP_COMPILER SELFHOST_COMPILER OUTPUT_DIRECTORY" >&2
	exit 2
fi

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
bootstrap=$1
selfhost=$2
output=$3

for compiler in "$bootstrap" "$selfhost"; do
	[ -x "$compiler" ] || { echo "compiler is not executable: $compiler" >&2; exit 2; }
done
if [ -e "$output" ] && [ ! -d "$output" ]; then
	echo "output is not a directory: $output" >&2
	exit 2
fi
mkdir -p "$output"
if [ -n "$(find "$output" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
	echo "output directory is not empty: $output" >&2
	exit 2
fi
output=$(CDPATH= cd -- "$output" && pwd)

base_runtime_args=${MEH_TEST_RUNTIME_ARGS:-}
profiles=${MEH_SEC3_PROFILES:-0,1,2,3,s}
profile_list=$(printf '%s' "$profiles" | tr ',' ' ')
[ -n "$profile_list" ] || { echo 'MEH_SEC3_PROFILES must select at least one profile' >&2; exit 2; }
for profile in $profile_list; do
	case "$profile" in
		0) selfhost_opt='--opt none' ;;
		1) selfhost_opt='--opt debug' ;;
		2) selfhost_opt='--opt balanced' ;;
		3) selfhost_opt='--opt speed' ;;
		s) selfhost_opt='--opt size' ;;
	esac
	label="O$profile"
	profile_output="$output/$label"
	{
		printf 'profile: -O%s\n' "$profile"
		printf 'bootstrap arguments: -O%s\n' "$profile"
		printf 'selfhost arguments: %s\n' "$selfhost_opt"
	} >"$output/$label.txt"
	echo "start: SEC-3 $label"
	MEH_SEC3_PROFILE="-O$profile" \
	MEH_SEC3_BOOTSTRAP_ARGS="-O$profile" \
	MEH_SEC3_SELFHOST_ARGS="$selfhost_opt" \
	MEH_TEST_RUNTIME_ARGS="$base_runtime_args" \
	"$test_root/security/sec3_acceptance.sh" "$bootstrap" "$selfhost" "$profile_output"
	echo "pass: SEC-3 $label"
done

printf 'completed: '; date -u '+%Y-%m-%dT%H:%M:%SZ' >"$output/completed.txt"
echo "SEC-3 optimisation matrix passed; evidence: $output"
