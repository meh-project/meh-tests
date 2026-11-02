#!/bin/bash
# Generate review evidence; successful generation does not certify constant time.
set -euo pipefail
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
bootstrap=${1:?usage: private_code_review.sh BOOTSTRAP SELFHOST OUTPUT_DIRECTORY}
selfhost=${2:?pass the self-hosted compiler}
output=${3:?pass a new output directory}
[[ ! -e "$output" ]] || { echo 'review output already exists' >&2; exit 1; }
mkdir -p "$output"
opt=$(sh "$root/scripts/llvm-tool.sh" opt)
llc=$(sh "$root/scripts/llvm-tool.sh" llc)
bound=$(command -v gtimeout || command -v timeout)
export  MEH_CACHE_DIR="$output/cache"
git -C "$root" rev-parse HEAD > "$output/revision.txt"
git -C "$test_root" rev-parse HEAD > "$output/test-revision.txt"
git -C "$root" diff -- stdlib/crypto mehc > "$output/source.diff"
# Include untracked source files too: an in-progress compiler can depend on them.
git -C "$root" ls-files -co --exclude-standard -z -- mehc stdlib scripts tests/security |
	(cd "$root" && xargs -0 shasum -a 256) > "$output/sources.sha256"
git -C "$test_root" ls-files -z | (cd "$test_root" && xargs -0 shasum -a 256) > "$output/test-sources.sha256"
"$opt" --version > "$output/llvm.txt"
. "$root/scripts/bootstrap-lib.sh"
bootstrap_root=$(meh_bootstrap_root "$root")
git -C "$bootstrap_root" diff -- v0 > "$output/bootstrap.diff"
git -C "$bootstrap_root" ls-files -z -- v0 | while IFS= read -r -d '' source; do shasum -a 256 "$bootstrap_root/$source"; done > "$output/bootstrap-sources.sha256"
shasum -a 256 "$bootstrap" "$selfhost" > "$output/compilers.sha256"
shasum -a 256 "$test_root/security/private_code/main.meh" > "$output/fixture.sha256"
for compiler_kind in bootstrap selfhost; do
	compiler=$bootstrap
	[[ "$compiler_kind" != selfhost ]] || compiler=$selfhost
	for target in darwin/arm64 darwin/x86_64 linux/arm64 linux/x86_64; do
		for level in 0 1 2 3 s; do
			case_dir="$output/$compiler_kind-${target//\//-}-O$level"
			mkdir "$case_dir"
			echo "generate: ${case_dir##*/}"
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
				-T "$target" "$compiler_opt" ${compiler_extra:+"$compiler_extra"} -o "$case_dir/raw.ll" --force > "$case_dir/emission.log" 2>&1
			ir_level=$level
			[[ "$level" != s ]] || ir_level=2
			backend_level=$ir_level
			cpu=(-mcpu=generic)
			# stage1 uses TargetMachine's default O2 backend for every IR level.
			if [[ "$compiler_kind" == bootstrap ]]; then backend_level=2; cpu=(-mcpu=generic); fi
			reserve=(-relocation-model=pic)
			[[ "$target" != darwin/x86_64 ]] || reserve+=(-mattr=+reserve-r15)
			{
				printf '%q ' "$compiler" emit-ir --stdlib "$root/stdlib" "$test_root/security/private_code/main.meh" -T "$target" "$compiler_opt" ${compiler_extra:+"$compiler_extra"} -o "$case_dir/raw.ll" --force
				printf '\n'
				printf '%q ' "$opt" "-O$ir_level" "${cpu[@]}" -S "$case_dir/raw.ll" -o "$case_dir/optimised.ll"
				printf '\n'
				printf '%q ' "$llc" "-O$backend_level" "${cpu[@]}" "${reserve[@]}" -filetype=asm "$case_dir/optimised.ll" -o "$case_dir/code.s"
				printf '\n'
			} > "$case_dir/commands.txt"
			"$bound" -k 2 600 "$opt" "-O$ir_level" "${cpu[@]}" -S "$case_dir/raw.ll" -o "$case_dir/optimised.ll" > "$case_dir/opt.log" 2>&1
			"$bound" -k 2 600 "$llc" "-O$backend_level" "${cpu[@]}" "${reserve[@]}" \
				-filetype=asm "$case_dir/optimised.ll" -o "$case_dir/code.s" > "$case_dir/llc.log" 2>&1
			if [[ "$target" == darwin/x86_64 ]]; then
				awk -f "$test_root/security/check_stack_register.awk" "$case_dir/code.s"
			fi
			shasum -a 256 "$case_dir/raw.ll" "$case_dir/optimised.ll" "$case_dir/code.s" > "$case_dir/artefacts.sha256"
		done
	done
done
echo 'Generated 40 combinations. Semantic and machine-code review is still required.'
