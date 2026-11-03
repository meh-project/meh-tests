#!/bin/bash
# Supplement the LLVM matrix with the native runtime dependencies it calls.
set -euo pipefail
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
output=${1:?usage: private_code_native_review.sh NEW_OUTPUT_DIRECTORY}
[[ ! -e "$output" ]] || { echo 'native review output already exists' >&2; exit 1; }
mkdir -p "$output"
clang=$(sh "$root/scripts/llvm-tool.sh" clang)
objdump=$(sh "$root/scripts/llvm-tool.sh" llvm-objdump)
bound=$(command -v gtimeout || command -v timeout)
"$clang" --version > "$output/clang.txt"
"$objdump" --version > "$output/objdump.txt"
for target in darwin_arm64 darwin_x86_64 linux_arm64 linux_x86_64; do
	case "$target" in
		darwin_arm64) triple=arm64-apple-macosx13.0 ;;
		darwin_x86_64) triple=x86_64-apple-macosx13.0 ;;
		linux_arm64) triple=aarch64-unknown-linux-gnu ;;
		linux_x86_64) triple=x86_64-unknown-linux-gnu ;;
	esac
	for component in context bridge_alias syscall; do
		stem="$output/$component-$target"
		source="$root/stdlib/runtime/asm/${component}_${target}.s"
		printf '%q ' "$clang" -target "$triple" -c "$source" -o "$stem.o" > "$stem.command"
		printf '\n' >> "$stem.command"
		"$bound" -k 2 60 "$clang" -target "$triple" -c "$source" -o "$stem.o" > "$stem.build.log" 2>&1
		"$bound" -k 2 60 "$objdump" -dr "$stem.o" > "$stem.disassembly"
		shasum -a 256 "$source" "$stem.o" "$stem.disassembly" > "$stem.sha256"
	done
done
echo 'Generated native runtime evidence for all four targets; review is still required.'
