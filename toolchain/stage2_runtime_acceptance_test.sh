#!/bin/sh
# Add the TLS peer acceptance job to the retained stage-2 runtime regressions.
set -eu
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
MEH_STAGE2_TLS_ACCEPTANCE=1 exec sh "$root/tests/toolchain/stage2_runtime_matrix_test.sh" "$@"
