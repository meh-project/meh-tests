#!/bin/sh
# Unit checks for local ARM64/HVF QEMU preflight validation without a guest.
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
script="$test_root/scripts/qemu-linux-sec3-preflight.sh"
tmpd=$(mktemp -d)
trap 'rm -rf "$tmpd"' EXIT HUP INT TERM
touch "$tmpd/image" "$tmpd/seed" "$tmpd/code" "$tmpd/vars" "$tmpd/key" "$tmpd/known-hosts"

if "$script" --image "$tmpd/image" --seed "$tmpd/seed" --uefi-code "$tmpd/code" --uefi-vars "$tmpd/vars" --ssh-user user --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/reports" --host-key-alias 'bad alias' >/dev/null 2>&1; then
	echo 'accepted an unsafe host-key alias' >&2
	exit 1
fi
if "$script" --image "$tmpd/missing" --seed "$tmpd/seed" --uefi-code "$tmpd/code" --uefi-vars "$tmpd/vars" --ssh-user user --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/reports" >/dev/null 2>&1; then
	echo 'accepted a missing backing image' >&2
	exit 1
fi
mkdir "$tmpd/nonempty"
touch "$tmpd/nonempty/evidence"
if "$script" --image "$tmpd/image" --seed "$tmpd/seed" --uefi-code "$tmpd/code" --uefi-vars "$tmpd/vars" --ssh-user user --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/nonempty" >/dev/null 2>&1; then
	echo 'accepted a non-empty reports directory' >&2
	exit 1
fi

mock="$tmpd/mock"
mkdir "$mock"
printf '%s\n' '#!/bin/sh' 'if [ "$1" = info ]; then echo "{\"format\": \"qcow2\"}"; exit 0; fi' 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"' 'last=; for arg; do last=$arg; done; touch "$last"' >"$mock/qemu-img"
printf '%s\n' '#!/bin/sh' 'case "$1" in' '--version) echo "QEMU emulator version 11.1.1"; exit 0 ;;' '-accel) [ "${MEH_MOCK_NO_HVF:-}" = 1 ] || echo hvf; exit 0 ;;' 'esac' 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"' 'while :; do sleep 1; done' >"$mock/qemu-system-aarch64"
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"' 'case "$*" in *" true") exit 0 ;; *"tar -C"*) tar -tf - >>"$MEH_MOCK_LOG"; exit 0 ;; *"sh -s"*) cat >>"$MEH_MOCK_LOG"; exit 0 ;; esac' 'exit 1' >"$mock/ssh"
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"' 'for arg; do out=$arg; done; mkdir -p "$out"; touch "$out/completed.txt"' >"$mock/scp"
chmod +x "$mock"/*

if MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_SSH="$mock/ssh" MEH_SCP="$mock/scp" MEH_MOCK_LOG="$tmpd/no-hvf.log" MEH_MOCK_NO_HVF=1 \
	"$script" --image "$tmpd/image" --seed "$tmpd/seed" --uefi-code "$tmpd/code" --uefi-vars "$tmpd/vars" --ssh-user user --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/no-hvf" >/dev/null 2>&1; then
	echo 'accepted QEMU without HVF' >&2
	exit 1
fi

before=$(shasum -a 256 "$tmpd/image" | awk '{print $1}')
MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_SSH="$mock/ssh" MEH_SCP="$mock/scp" MEH_MOCK_LOG="$tmpd/run.log" MEH_QEMU_READY_ATTEMPTS=1 \
	"$script" --image "$tmpd/image" --seed "$tmpd/seed" --uefi-code "$tmpd/code" --uefi-vars "$tmpd/vars" --ssh-user user --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/collected" --timeout 1 >/dev/null
after=$(shasum -a 256 "$tmpd/image" | awk '{print $1}')
[ "$before" = "$after" ] || { echo 'backing image was changed' >&2; exit 1; }
rg -q -- '-b' "$tmpd/run.log" || { echo 'overlay was not backed by the immutable image' >&2; exit 1; }
rg -q 'accel=hvf' "$tmpd/run.log" || { echo 'QEMU command did not require HVF acceleration' >&2; exit 1; }
rg -q 'readonly=on,file=' "$tmpd/run.log" || { echo 'UEFI code was not read-only' >&2; exit 1; }
rg -q 'HostKeyAlias=sec3-qemu-arm64' "$tmpd/run.log" || { echo 'guest host key was not pinned to its alias' >&2; exit 1; }
if rg -Fq "$tmpd/vars" "$tmpd/run.log"; then
	echo 'QEMU used the source UEFI variables instead of an isolated copy' >&2
	exit 1
fi
[ -f "$tmpd/collected/completed.txt" ] || { echo 'report collection failed' >&2; exit 1; }
rg -q '^image sha256 before: ' "$tmpd/collected/qemu-environment.txt" || { echo 'missing image hash before run' >&2; exit 1; }
rg -q '^image sha256 after: ' "$tmpd/collected/qemu-environment.txt" || { echo 'missing image hash after run' >&2; exit 1; }
echo 'QEMU SEC-3 preflight validation: ok'
# All three source roots must be staged, and the guest must use explicit roots.
rg -q '^mehc/' "$tmpd/run.log" || { echo 'compiler archive missing' >&2; exit 1; }
rg -q '^wycheproof/run.sh$' "$tmpd/run.log" || { echo 'extended test archive missing' >&2; exit 1; }
rg -q '^start.sh$' "$tmpd/run.log" || { echo 'bootstrap archive missing' >&2; exit 1; }
rg -q 'export MEH_COMPILER_ROOT=' "$tmpd/run.log" || { echo 'remote compiler root missing' >&2; exit 1; }
rg -q 'export MEH_TEST_ROOT=' "$tmpd/run.log" || { echo 'remote test root missing' >&2; exit 1; }
rg -q 'MEH_SEC3_TEST_REVISION=' "$tmpd/run.log" || { echo 'test revision missing' >&2; exit 1; }
