#!/bin/sh
# Verify that SCHEMA_LIST is exactly the transitive schema closure of VECTOR_LIST.
set -eu

if [ "$#" -ne 4 ]; then
	echo "usage: $0 VECTOR_DIRECTORY SCHEMA_DIRECTORY VECTOR_LIST SCHEMA_LIST" >&2
	exit 2
fi

vectors=$1
schemas=$2
vector_list=$3
schema_list=$4
closure=$(mktemp "${TMPDIR:-/tmp}/meh-wycheproof-schemas.XXXXXX")
listed="$closure.listed"
snapshot="$closure.snapshot"
trap 'rm -f "$closure" "$listed" "$snapshot"' EXIT HUP INT TERM

while IFS= read -r name; do
	[ -n "$name" ] || continue
	file="$vectors/$name"
	[ -f "$file" ] || { echo "schema closure: missing vector $name" >&2; exit 1; }
	jq -er '.schema' "$file" >>"$closure"
done <"$vector_list"

while :; do
	LC_ALL=C sort -u "$closure" -o "$closure"
	before=$(wc -l <"$closure" | tr -d ' ')
	cp "$closure" "$snapshot"
	while IFS= read -r name; do
		file="$schemas/$name"
		[ -f "$file" ] || { echo "schema closure: missing schema $name" >&2; exit 1; }
		jq -r '.. | objects | .["$ref"]? // empty' "$file" |
		while IFS= read -r ref; do
			case $ref in
				''|'#'*) continue ;;
			esac
			dependency=${ref%%#*}
			case $dependency in
				*://*|/*|../*|*/../*|*/*)
					echo "schema closure: unsupported reference $ref in $name" >&2
					exit 1
					;;
			esac
			printf '%s\n' "$dependency" >>"$closure"
		done
	done <"$snapshot"
	LC_ALL=C sort -u "$closure" -o "$closure"
	after=$(wc -l <"$closure" | tr -d ' ')
	[ "$before" -eq "$after" ] && break
done

LC_ALL=C sort "$schema_list" >"$listed"
if ! cmp -s "$closure" "$listed"; then
	echo "schema closure: $schema_list does not match the required closure" >&2
	diff -u "$listed" "$closure" >&2 || true
	exit 1
fi
