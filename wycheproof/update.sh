#!/bin/sh
# Refresh the offline audit corpus from one immutable upstream revision.
set -eu

if [ "$#" -ne 1 ]; then
	echo "usage: $0 FULL_UPSTREAM_COMMIT" >&2
	exit 2
fi

commit=$1
case "$commit" in
	*[!0-9a-f]*|'') echo "update: commit must be 40 lowercase hexadecimal characters" >&2; exit 2 ;;
esac
[ "${#commit}" -eq 40 ] || { echo "update: commit must contain 40 characters" >&2; exit 2; }

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
audit="$test_root/wycheproof"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/meh-wycheproof-update.XXXXXX")
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

command -v curl >/dev/null || { echo "update: curl is required" >&2; exit 2; }
command -v go >/dev/null || { echo "update: Go is required for upstream lint" >&2; exit 2; }
command -v jq >/dev/null || { echo "update: jq is required" >&2; exit 2; }

curl -fsSL --retry 2 -o "$tmp/upstream.tar.gz" \
	"https://github.com/C2SP/wycheproof/archive/$commit.tar.gz"
tar -xzf "$tmp/upstream.tar.gz" -C "$tmp"
upstream="$tmp/wycheproof-$commit"
[ -d "$upstream/testvectors_v1" ] || { echo "update: downloaded archive is incomplete" >&2; exit 1; }

(
	cd "$upstream"
	GOEXPERIMENT=jsonv2 go run ./tools/vectorgen fmt --check 'testvectors_v1/*.json'
	GOEXPERIMENT=jsonv2 go run ./tools/vectorgen lint
)
sh "$audit/check-schema-closure.sh" "$upstream/testvectors_v1" \
	"$upstream/schemas" "$audit/vectors.txt" "$audit/schemas.txt"

stage="$tmp/corpus"
mkdir -p "$stage/testvectors_v1" "$stage/schemas"
while IFS= read -r name; do
	[ -n "$name" ] || continue
	cp "$upstream/testvectors_v1/$name" "$stage/testvectors_v1/$name"
done <"$audit/vectors.txt"
while IFS= read -r name; do
	[ -n "$name" ] || continue
	cp "$upstream/schemas/$name" "$stage/schemas/$name"
done <"$audit/schemas.txt"
cp "$upstream/LICENSE" "$stage/LICENSE"

vector_count=$(find "$stage/testvectors_v1" -type f -name '*.json' | wc -l | tr -d ' ')
schema_count=$(find "$stage/schemas" -type f -name '*.json' | wc -l | tr -d ' ')
[ "$vector_count" -eq 58 ] || { echo "update: expected 58 vectors, found $vector_count" >&2; exit 1; }
[ "$schema_count" -eq 21 ] || { echo "update: expected 21 schemas, found $schema_count" >&2; exit 1; }

valid=0 invalid=0 acceptable=0 total=0
while IFS= read -r name; do
	file="$stage/testvectors_v1/$name"
	declared=$(jq -er '.numberOfTests' "$file")
	actual=$(jq -er '[.testGroups[].tests[]] | length' "$file")
	[ "$declared" -eq "$actual" ] || { echo "update: numberOfTests mismatch in $name" >&2; exit 1; }
	v=$(jq '[.testGroups[].tests[] | select(.result == "valid")] | length' "$file")
	i=$(jq '[.testGroups[].tests[] | select(.result == "invalid")] | length' "$file")
	a=$(jq '[.testGroups[].tests[] | select(.result == "acceptable")] | length' "$file")
	known=$((v + i + a))
	[ "$known" -eq "$actual" ] || { echo "update: unknown result classification in $name" >&2; exit 1; }
	valid=$((valid + v)); invalid=$((invalid + i)); acceptable=$((acceptable + a)); total=$((total + actual))
done <"$audit/vectors.txt"
[ "$total" -eq 11086 ] && [ "$valid" -eq 4866 ] && [ "$invalid" -eq 5953 ] && [ "$acceptable" -eq 267 ] || {
	echo "update: pinned result totals changed ($total/$valid/$invalid/$acceptable)" >&2
	exit 1
}

while read -r name ids; do
	case "$name" in ''|'#'*) continue ;; esac
	file="$stage/testvectors_v1/$name"
	[ -f "$file" ] || { echo "update: smoke vector is not allowlisted: $name" >&2; exit 1; }
	for id in $ids; do
		matches=$(jq --argjson id "$id" '[.testGroups[].tests[] | select(.tcId == $id)] | length' "$file")
		[ "$matches" -eq 1 ] || {
			echo "update: smoke tcId $id occurs $matches times in $name" >&2
			exit 1
		}
	done
done <"$audit/smoke.txt"

{
	echo "C2SP Wycheproof corpus for the Meh regression audit."
	echo "Upstream: https://github.com/C2SP/wycheproof"
	echo "Commit: $commit"
	echo "Vectors: 58 unchanged files from testvectors_v1"
	echo "Schemas: 21-file dependency closure"
	echo "Licence: Apache-2.0 (see LICENSE)"
} >"$stage/PROVENANCE"
(
	cd "$stage"
	find LICENSE PROVENANCE schemas testvectors_v1 -type f -print | LC_ALL=C sort | xargs shasum -a 256
) >"$stage/SHA256SUMS"

rm -rf "$audit/corpus"
mv "$stage" "$audit/corpus"
echo "updated Wycheproof corpus at $commit"
