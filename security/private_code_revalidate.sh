#!/bin/bash
# Confirm that native-only fixes did not alter the recorded LLVM matrix.
set -euo pipefail
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
bootstrap=${1:?usage: private_code_revalidate.sh BOOTSTRAP SELFHOST MATRIX}
selfhost=${2:?pass the self-hosted compiler}
matrix=${3:?pass the recorded matrix directory}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
bound=$(command -v gtimeout || command -v timeout)
export  MEH_CACHE_DIR="$tmp/cache"
count=0
for compiler_kind in bootstrap selfhost; do
	compiler=$bootstrap
	[[ "$compiler_kind" != selfhost ]] || compiler=$selfhost
	for target in darwin/arm64 darwin/x86_64 linux/arm64 linux/x86_64; do
		for level in 0 1 2 3 s; do
			name="$compiler_kind-${target//\//-}-O$level"
			compiler_opt="-O$level"
			compiler_extra=""
			if [[ "$compiler_kind" == selfhost ]]; then
				compiler_extra=--profile-symbols
				case "$level" in
					0) compiler_opt='--opt=none' ;;
					1) compiler_opt='--opt=debug' ;;
					2) compiler_opt='--opt=balanced' ;;
					3) compiler_opt='--opt=speed' ;;
					s) compiler_opt='--opt=size' ;;
				esac
			fi
			"$bound" -k 2 600 "$compiler" emit-ir --stdlib "$root/stdlib" "$test_root/security/private_code/main.meh" \
				-T "$target" "$compiler_opt" ${compiler_extra:+"$compiler_extra"} \
				-o "$tmp/raw.ll" --force > "$tmp/emission.log" 2>&1 || {
				cat "$tmp/emission.log" >&2; exit 1;
			}
			cmp "$tmp/raw.ll" "$matrix/$name/raw.ll" || { echo "IR changed: $name" >&2; exit 1; }
			echo "unchanged: $name"
			count=$((count + 1))
		done
	done
done
echo "Revalidated $count raw-IR artefacts; native code requires separate evidence."
