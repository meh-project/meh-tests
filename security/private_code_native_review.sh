#!/bin/bash
# Compatibility entry point; the LLVM runner is canonical.
set -euo pipefail
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
exec bash "${MEH_TEST_ROOT:-$test_root}/llvm/private_code_native_review.sh" "$@"
