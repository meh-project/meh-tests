#!/bin/bash
# Bounded, offline regression for relocation, compatibility and BSD delegation.
set -euo pipefail
checkout=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/meh-llvm-relocation.XXXXXX")
trap 'rm -rf "$work"' EXIT
work=$(CDPATH= cd -- "$work" && pwd -P)
tests="$work/space parent/meh-tests"
compiler_root="$work/space parent/meh"
mkdir -p "$tests"/{llvm,security,toolchain/fixtures,scripts,wycheproof} \
	"$compiler_root"/{mehc,stdlib,ennui,scripts,tests/toolchain} "$work/bin" "$work/prefix/bin"
cp -R "$checkout/llvm/." "$tests/llvm/"
cp "$checkout/scripts/roots.sh" "$tests/scripts/"
cp "$checkout"/security/private_code*sh "$tests/security/"
cp "$checkout/toolchain/ennui_qemu_test.sh" "$checkout/toolchain/bsd_smoke_test.sh" "$tests/toolchain/"
export MEH_TEST_ROOT="$tests" MEH_COMPILER_ROOT="$compiler_root"
export MEH_BOOTSTRAP_ROOT="$work/bootstrap" MEH_MOCK_LOG="$work/calls"
mkdir -p "$MEH_BOOTSTRAP_ROOT"
cat > "$compiler_root/scripts/bootstrap-lib.sh" <<'EOF'
meh_bootstrap_root() { printf '%s\n' "$MEH_BOOTSTRAP_ROOT"; }
EOF
cat > "$compiler_root/scripts/llvm-tool.sh" <<'EOF'
printf '%s/%s\n' "$MEH_MOCK_BIN" "$1"
EOF
cat > "$work/bin/compiler" <<'EOF'
#!/bin/sh
set -eu
printf 'compiler' >> "$MEH_MOCK_LOG"
printf ' <%s>' "$@" >> "$MEH_MOCK_LOG"
printf '\n' >> "$MEH_MOCK_LOG"
[ "${MOCK_COMPILER_FAIL:-0}" = 0 ] || exit 17
command=$1
output=
while [ "$#" -gt 0 ]; do
	if [ "$1" = -o ]; then output=$2; shift; fi
	shift
done
if [ "$command" = emit-ir ]; then
	printf 'deterministic IR\n' > "$output"
else
	printf '#!/bin/sh\nexit 0\n' > "$output"
	chmod +x "$output"
fi
EOF
cat > "$work/bin/llvm-tool" <<'EOF'
#!/bin/sh
set -eu
name=${0##*/}
printf '%s' "$name" >> "$MEH_MOCK_LOG"
printf ' <%s>' "$@" >> "$MEH_MOCK_LOG"
printf '\n' >> "$MEH_MOCK_LOG"
[ "${MOCK_TOOL_FAIL:-}" != "$name" ] || exit 19
[ "${1:-}" != --version ] || { echo 'stub tool'; exit 0; }
output=
while [ "$#" -gt 0 ]; do
	if [ "$1" = -o ]; then output=$2; shift; fi
	shift
done
[ -z "$output" ] || : > "$output"
EOF
cat > "$work/bin/git" <<'EOF'
#!/bin/sh
case "$*" in *rev-parse*) echo stub-revision ;; esac
EOF
cat > "$work/bin/qemu-system-aarch64" <<'EOF'
#!/bin/sh
echo PASS
EOF
cat > "$work/bin/peer" <<'EOF'
#!/bin/sh
printf 'peer <%s>\n' "$0" >> "$MEH_MOCK_LOG"
EOF
chmod +x "$work/bin/"*
for name in opt llc clang llvm-objdump llvm-readobj; do ln -s llvm-tool "$work/bin/$name"; done
cp "$work/bin/llc" "$work/prefix/bin/llc"
export MEH_MOCK_BIN="$work/bin" PATH="$work/bin:$PATH"
export MEH_COMPILER="$work/bin/compiler" MEH_BSD_COMPILER="$work/bin/compiler" MEH_STAGE1="$work/bin/compiler"
touch "$compiler_root/ennui/ennui.meh"
mkdir -p "$compiler_root/stdlib/runtime/asm"
for target in darwin_arm64 darwin_x86_64 linux_arm64 linux_x86_64; do
	for component in context bridge_alias syscall; do
		touch "$compiler_root/stdlib/runtime/asm/${component}_${target}.s"
	done
done
cp "$work/bin/peer" "$compiler_root/tests/toolchain/syscall_metadata_test.sh"
for name in tls_ecdsa_client tls_ed25519_client tls_client_auth http2_tls_interop; do
	cp "$work/bin/peer" "$tests/toolchain/${name}_test.sh"
done
run() { perl -e 'alarm 20; exec @ARGV' "$@"; }
expect_failure()
{
	local expected=$1
	shift
	local status=0
	run "$@" > "$work/failure.log" 2>&1 || status=$?
	[ "$status" -eq "$expected" ] || { cat "$work/failure.log" >&2; echo "expected $expected, got $status" >&2; exit 1; }
}
cd /
# Test the forwarding contract independently of the canonical runner's CLI.
for pair in 'security/private_code_review bash' 'security/private_code_native_review bash' \
	'security/private_code_revalidate bash' 'toolchain/ennui_qemu_test sh'; do
	read -r old interpreter <<< "$pair"
	name=${old##*/}
	mv "$tests/llvm/$name.sh" "$tests/llvm/$name.real"
	cat > "$tests/llvm/$name.sh" <<'EOF'
#!/bin/sh
[ "$#" = 3 ] && [ "$1" = 'argument with spaces' ] && [ "$2" = '' ] && [ "$3" = '--flag' ] || exit 98
[ "$MEH_COMPILER_ROOT" = "$MEH_EXPECTED_ROOT" ] || exit 99
exit 23
EOF
	export MEH_EXPECTED_ROOT="$compiler_root"
	expect_failure 23 "$interpreter" "$checkout/$old.sh" 'argument with spaces' '' --flag
	mv "$tests/llvm/$name.real" "$tests/llvm/$name.sh"
done
# Real canonical scripts, stub tools: all 40 IR cases, native cases and QEMU.
run bash "$tests/security/private_code_review.sh" "$MEH_COMPILER" "$MEH_COMPILER" "$work/matrix" > "$work/review.log"
[ "$(find "$work/matrix" -name raw.ll | wc -l | tr -d ' ')" = 40 ]
run bash "$tests/security/private_code_revalidate.sh" "$MEH_COMPILER" "$MEH_COMPILER" "$work/matrix" > "$work/revalidate.log"
run bash "$tests/security/private_code_native_review.sh" "$work/native" > "$work/native.log"
[ "$(find "$work/native" -name '*.o' | wc -l | tr -d ' ')" = 12 ]
run sh "$tests/toolchain/ennui_qemu_test.sh" > "$work/ennui.log"
expect_failure 1 env MOCK_COMPILER_FAIL=1 sh "$tests/llvm/ennui_qemu_test.sh"
expect_failure 19 env MOCK_TOOL_FAIL=clang bash "$tests/llvm/private_code_native_review.sh" "$work/failed-native"
expect_failure 19 env MOCK_TOOL_FAIL=opt bash "$tests/llvm/private_code_review.sh" "$MEH_COMPILER" "$MEH_COMPILER" "$work/failed-review"
printf 'changed IR\n' > "$work/matrix/bootstrap-darwin-arm64-O0/raw.ll"
expect_failure 1 bash "$tests/llvm/private_code_revalidate.sh" "$MEH_COMPILER" "$MEH_COMPILER" "$work/matrix"
grep -Fq 'IR changed: bootstrap-darwin-arm64-O0' "$work/failure.log"
# Object tests preserve both targets, prefix preference, PATH fallback and errors.
: > "$MEH_MOCK_LOG"
run env MEH_LLVM_PREFIX="$work/prefix" sh "$tests/llvm/bsd_object_emission_test.sh" > "$work/objects.log"
for target in freebsd/x86_64 freebsd/arm64; do grep -Fq "<--target> <$target>" "$MEH_MOCK_LOG"; done
[ "$(grep -c '^llc ' "$MEH_MOCK_LOG")" = 2 ]
# Distinguish prefix selection from PATH selection using a failing PATH llc.
rm "$work/bin/llc"
printf '#!/bin/sh\nexit 29\n' > "$work/bin/llc"
chmod +x "$work/bin/llc"
run env MEH_LLVM_PREFIX="$work/prefix" sh "$tests/llvm/bsd_object_emission_test.sh" > "$work/prefix.log"
expect_failure 1 env MEH_LLVM_PREFIX="$work/missing-prefix" sh "$tests/llvm/bsd_object_emission_test.sh"
grep -Fq 'llc failed for freebsd/x86_64' "$work/failure.log"
rm "$work/bin/llc"
ln -s llvm-tool "$work/bin/llc"
run env MEH_LLVM_PREFIX="$work/missing-prefix" sh "$tests/llvm/bsd_object_emission_test.sh" > "$work/fallback.log"
expect_failure 1 env MOCK_COMPILER_FAIL=1 sh "$tests/llvm/bsd_object_emission_test.sh"
grep -Fq 'emit-ir failed for freebsd/x86_64' "$work/failure.log"
expect_failure 1 env MOCK_TOOL_FAIL=llc sh "$tests/llvm/bsd_object_emission_test.sh"
# A missing llc must fail rather than silently dropping either target.
mkdir "$work/no-llvm"
for tool in dirname mktemp rm; do ln -s "$(command -v "$tool")" "$work/no-llvm/$tool"; done
expect_failure 1 env PATH="$work/no-llvm" /bin/sh "$tests/llvm/bsd_object_emission_test.sh"
grep -Fq 'llc not found for freebsd/x86_64' "$work/failure.log"
# Verify that BSD smoke actually delegates, including failure propagation.
: > "$MEH_MOCK_LOG"
run env MEH_BSD_SKIP_LANG=1 MEH_BSD_FETCH=0 sh "$tests/toolchain/bsd_smoke_test.sh" > "$work/bsd.log"
for target in freebsd/x86_64 freebsd/arm64; do grep -Fq "<--target> <$target>" "$MEH_MOCK_LOG"; done
expect_failure 1 env MEH_BSD_SKIP_LANG=1 MEH_BSD_FETCH=0 MOCK_TOOL_FAIL=llc sh "$tests/toolchain/bsd_smoke_test.sh"
grep -Fq 'cross-architecture objects failed' "$work/failure.log"
# Compatibility fixtures/helpers must be relative links to identical contents.
for pair in 'security/private_code llvm/private_code' \
	'security/private_code_closure.go llvm/private_code_closure.go' \
	'security/check_stack_register.awk llvm/check_stack_register.awk' \
	'toolchain/fixtures/ennui_svc llvm/fixtures/ennui_svc'; do
	read -r old canonical <<< "$pair"
	[ -L "$checkout/$old" ]
	[[ $(readlink "$checkout/$old") != /* ]]
	diff -r "$checkout/$old" "$checkout/$canonical"
done
echo 'LLVM relocation and BSD extraction: ok'
