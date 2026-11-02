#!/bin/sh
set -eu
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
# Native and public API coverage share one generated fixture and build setup.
exec sh "$test_root/toolchain/aes_api_test.sh" "$@"
