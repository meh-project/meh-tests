#!/bin/sh
# Compatibility entry point; the LLVM runner is canonical.
set -eu
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
exec sh "${MEH_TEST_ROOT:-$test_root}/llvm/ennui_qemu_test.sh" "$@"
