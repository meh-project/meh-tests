#!/bin/sh
# Execute the vendored audit without network access.
set -eu

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
	echo "usage: $0 COMPILER MODE [OUTPUT_DIRECTORY]" >&2
	exit 2
fi

compiler=$1
mode=$2
workers=${MEH_WYCHEPROOF_WORKERS:-2}
compiler_args=${MEH_WYCHEPROOF_COMPILER_ARGS:-}
case "$mode" in smoke|full) ;; *) echo "run: mode must be smoke or full" >&2; exit 2 ;; esac
case "$workers" in ''|*[!0-9]*|0) echo "run: MEH_WYCHEPROOF_WORKERS must be a positive integer" >&2; exit 2 ;; esac
[ -x "$compiler" ] || { echo "run: compiler is not executable: $compiler" >&2; exit 2; }

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
audit="$test_root/wycheproof"
temporary=false
if [ "$#" -eq 3 ]; then
	output=$3
	if [ -e "$output" ] && [ ! -d "$output" ]; then
		echo "run: output is not a directory: $output" >&2
		exit 2
	fi
	mkdir -p "$output"
	if [ -n "$(find "$output" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
		echo "run: output directory is not empty: $output" >&2
		exit 2
	fi
	output=$(CDPATH= cd -- "$output" && pwd)
else
	output=$(mktemp -d "${TMPDIR:-/tmp}/meh-wycheproof-report.XXXXXX")
	temporary=true
fi
if [ "$temporary" = true ]; then trap 'rm -rf "$output"' EXIT HUP INT TERM; fi

command -v jq >/dev/null || { echo "run: jq is required for corpus validation" >&2; exit 2; }
command -v shasum >/dev/null || { echo "run: shasum is required for corpus validation" >&2; exit 2; }
(
	cd "$audit/corpus"
	shasum -a 256 -c SHA256SUMS >/dev/null
)
vector_files=$(find "$audit/corpus/testvectors_v1" -type f -name '*.json' | wc -l | tr -d ' ')
schema_files=$(find "$audit/corpus/schemas" -type f -name '*.json' | wc -l | tr -d ' ')
[ "$vector_files" -eq 58 ] || { echo "run: expected 58 vectors, found $vector_files" >&2; exit 1; }
[ "$schema_files" -eq 21 ] || { echo "run: expected 21 schemas, found $schema_files" >&2; exit 1; }
sh "$audit/check-schema-closure.sh" "$audit/corpus/testvectors_v1" \
	"$audit/corpus/schemas" "$audit/vectors.txt" "$audit/schemas.txt"

corpus_total=0
corpus_valid=0
corpus_invalid=0
corpus_acceptable=0
while IFS= read -r name; do
	[ -n "$name" ] || continue
	file="$audit/corpus/testvectors_v1/$name"
	[ -f "$file" ] || { echo "run: missing vector: $name" >&2; exit 1; }
	schema=$(jq -er '.schema' "$file")
	[ -f "$audit/corpus/schemas/$schema" ] || { echo "run: missing schema $schema for $name" >&2; exit 1; }
	declared=$(jq -er '.numberOfTests' "$file")
	actual=$(jq -er '[.testGroups[].tests[]] | length' "$file")
	[ "$declared" -eq "$actual" ] || { echo "run: numberOfTests mismatch in $name" >&2; exit 1; }
	v=$(jq '[.testGroups[].tests[] | select(.result == "valid")] | length' "$file")
	i=$(jq '[.testGroups[].tests[] | select(.result == "invalid")] | length' "$file")
	a=$(jq '[.testGroups[].tests[] | select(.result == "acceptable")] | length' "$file")
	[ $((v + i + a)) -eq "$actual" ] || { echo "run: unknown result in $name" >&2; exit 1; }
	corpus_total=$((corpus_total + actual)); corpus_valid=$((corpus_valid + v)); corpus_invalid=$((corpus_invalid + i)); corpus_acceptable=$((corpus_acceptable + a))
done <"$audit/vectors.txt"
[ "$corpus_total/$corpus_valid/$corpus_invalid/$corpus_acceptable" = "11086/4866/5953/267" ] || { echo "run: corpus totals differ from the pinned policy" >&2; exit 1; }

mkdir -p "$output/files" "$output/work"
{
	printf 'revision: '
	if ! git -C "$root" rev-parse HEAD 2>/dev/null; then
		printf '%s\n' "${MEH_SEC3_REVISION:-unavailable}"
	fi
	printf 'test revision: %s\n' "${MEH_SEC3_TEST_REVISION:-$(git -C "$test_root" rev-parse HEAD 2>/dev/null || echo unavailable)}"
	printf 'system: '; uname -a
	printf 'compiler: %s\ncompiler arguments: %s\nmode: %s\nworkers: %s\n' "$compiler" "$compiler_args" "$mode" "$workers"
	printf 'wycheproof: '; sed -n 's/^Commit: //p' "$audit/corpus/PROVENANCE"
	printf 'started: '; date -u '+%Y-%m-%dT%H:%M:%SZ'
} >"$output/environment.txt"

MEH_CACHE_DIR="$output/work/cache" "$compiler" build --stdlib "$root/stdlib" $compiler_args \
	"$audit/runner.meh" -o "$output/work/runner" --force >"$output/build.log" 2>&1 || {
	tail -120 "$output/build.log" >&2
	exit 1
}

run_vector()
{
	name=$1
	shift
	report="$output/files/$name.txt"
	"$output/work/runner" "$audit/corpus/testvectors_v1/$name" "$mode" "$@" >"$report" 2>&1
}

pids=""
running=0
while IFS= read -r name; do
	[ -n "$name" ] || continue
	set --
	if [ "$mode" = smoke ]; then
		line=$(awk -v file="$name" '$1 == file { print; exit }' "$audit/smoke.txt")
		[ -n "$line" ] || { echo "run: no smoke tcIDs for $name" >&2; exit 1; }
		set -- $line
		shift
		for id in "$@"; do
			matches=$(jq --argjson id "$id" '[.testGroups[].tests[] | select(.tcId == $id)] | length' \
				"$audit/corpus/testvectors_v1/$name")
			[ "$matches" -eq 1 ] || { echo "run: smoke tcId $id occurs $matches times in $name" >&2; exit 1; }
		done
	fi
	run_vector "$name" "$@" &
	pids="$pids $!"
	running=$((running + 1))
	if [ "$running" -eq "$workers" ]; then
		for pid in $pids; do wait "$pid" || true; done
		pids=""
		running=0
	fi
done <"$audit/vectors.txt"
for pid in $pids; do wait "$pid" || true; done

failures=0
executed=0
valid=0
invalid=0
acceptable=0
skipped=0
while IFS= read -r name; do
	[ -n "$name" ] || continue
	report="$output/files/$name.txt"
	summary=$(sed -n 's/^SUMMARY //p' "$report")
	if [ -z "$summary" ]; then
		echo "run: runner omitted summary for $name" >&2
		failures=$((failures + 1))
		continue
	fi
	file_skipped=0
	for field in $summary; do
		value=${field#*=}
		case "$field" in
			executed=*) executed=$((executed + value)) ;;
			valid=*) valid=$((valid + value)) ;;
			invalid=*) invalid=$((invalid + value)) ;;
			acceptable=*) acceptable=$((acceptable + value)) ;;
			skipped=*) file_skipped=$value; skipped=$((skipped + value)) ;;
			failures=*) failures=$((failures + value)) ;;
		esac
	done
	expected_skips=0
	case $name in
		rsa_pss_misc_test.json|rsa_pss_misc_params_test.json) expected_skips=54 ;;
	esac
	if [ "$file_skipped" -ne "$expected_skips" ]; then
		echo "run: unexpected skip count in $name: $file_skipped" >&2
		failures=$((failures + 1))
	fi
done <"$audit/vectors.txt"

if [ "$skipped" -ne 108 ]; then echo "run: expected exactly 108 SHA-1 skips, got $skipped" >&2; failures=$((failures + 1)); fi
if [ "$mode" = full ] && [ "$executed/$valid/$invalid/$acceptable" != "10978/4758/5953/267" ]; then
	echo "run: full result totals differ from policy" >&2
	failures=$((failures + 1))
fi
{
	printf 'mode=%s\nexecuted=%s\nvalid=%s\ninvalid=%s\nacceptable=%s\nskipped=%s\nfailures=%s\n' "$mode" "$executed" "$valid" "$invalid" "$acceptable" "$skipped" "$failures"
	printf 'completed='; date -u '+%Y-%m-%dT%H:%M:%SZ'
} >"$output/summary.txt"
if [ "$failures" -ne 0 ]; then
	echo "Wycheproof $mode audit failed with $failures failure(s); reports: $output" >&2
	exit 1
fi
echo "Wycheproof $mode audit passed ($executed cases, $skipped documented skips); reports: $output"
