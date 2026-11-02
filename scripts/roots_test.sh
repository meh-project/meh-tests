#!/bin/sh
# Exercise root discovery without compiling fixtures or contacting peers.
set -eu
checkout=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/meh-roots.XXXXXX")
work=$(CDPATH= cd -- "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT HUP INT TERM
mkdir -p "$work/space parent/meh/mehc" "$work/space parent/meh/stdlib" \
	"$work/space parent/meh-tests/security" "$work/space parent/meh-tests/wycheproof"
(
	cd /
	unset MEH_TEST_ROOT MEH_COMPILER_ROOT
	test_root="$work/space parent/meh-tests"
	. "$checkout/scripts/roots.sh"
	[ "$root" = "$work/space parent/meh" ]
	[ "$MEH_TEST_ROOT" = "$work/space parent/meh-tests" ]
)
(
	cd /
	test_root=/missing-default
	MEH_TEST_ROOT="$work/space parent/meh-tests"
	MEH_COMPILER_ROOT="$work/space parent/meh"
	. "$checkout/scripts/roots.sh"
	[ "$root" = "$MEH_COMPILER_ROOT" ]
)
if (test_root="$work/absent"; unset MEH_TEST_ROOT; . "$checkout/scripts/roots.sh") >"$work/error" 2>&1; then
	echo 'missing test checkout accepted' >&2; exit 1
fi
grep -q 'set MEH_TEST_ROOT' "$work/error"
if (test_root="$work/space parent/meh-tests"; unset MEH_TEST_ROOT; MEH_COMPILER_ROOT="$work/absent"; . "$checkout/scripts/roots.sh") >"$work/error" 2>&1; then
	echo 'missing compiler checkout accepted' >&2; exit 1
fi
grep -q 'set MEH_COMPILER_ROOT' "$work/error"
echo 'test and compiler root discovery: ok'
