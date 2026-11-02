# Sourced by runners after locating this checkout, independently of the cwd.
test_root=${MEH_TEST_ROOT:-$test_root}
[ -d "$test_root/wycheproof" ] && [ -d "$test_root/security" ] || {
	echo "error: extended test checkout missing: $test_root; set MEH_TEST_ROOT" >&2
	exit 2
}
test_root=$(CDPATH= cd -- "$test_root" && pwd -P)
root=${MEH_COMPILER_ROOT:-$test_root/../meh}
[ -d "$root/mehc" ] && [ -d "$root/stdlib" ] || {
	echo "error: compiler checkout missing: $root; set MEH_COMPILER_ROOT" >&2
	exit 2
}
root=$(CDPATH= cd -- "$root" && pwd -P)
ROOT=$root
export MEH_TEST_ROOT="$test_root" MEH_COMPILER_ROOT="$root"
