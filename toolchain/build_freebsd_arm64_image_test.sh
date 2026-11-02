#!/usr/bin/env bash
# Unit checks for FreeBSD ARM64 image preparation without starting a guest.
set -euo pipefail

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
script="$test_root/scripts/build-freebsd-arm64-image.sh"
tmpd=$(mktemp -d)
mode_of() {
	stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}
trap 'rm -rf "$tmpd"' EXIT HUP INT TERM
mock="$tmpd/mock"
mkdir "$mock"

printf '%s\n' '#!/bin/sh' 'case "$1" in -s) echo Darwin ;; -m) echo arm64 ;; esac' >"$mock/uname"
printf '%s\n' '#!/bin/sh' 'if [ "$1" = convert ]; then for arg; do output=$arg; done; cp /dev/null "$output"; exit 0; fi' 'if [ "$1" = resize ]; then exit 0; fi' 'exit 1' >"$mock/qemu-img"
printf '%s\n' '#!/bin/sh' 'case "$1" in --version) echo "QEMU emulator version 11.1.1"; exit 0 ;; -accel) echo hvf; exit 0 ;; esac' 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"' 'echo provisioned >&2' 'sleep 1' >"$mock/qemu-system-aarch64"
printf '%s\n' '#!/bin/sh' 'for arg; do if [ "$previous" = -f ]; then output=$arg; fi; previous=$arg; done' 'printf "private\n" >"$output"' 'printf "public\n" >"$output.pub"' >"$mock/ssh-keygen"
printf '%s\n' '#!/bin/sh' 'for arg; do if [ "$previous" = -o ]; then output=$arg; fi; input=$arg; previous=$arg; done' 'cp "$input/user-data" "$output"' >"$mock/hdiutil"
printf '%s\n' '#!/bin/sh' 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"' 'case "$*" in *meh-provisioning-failed*) exit 1 ;; esac' 'case "$*" in *meh-freebsd-prerequisites*) if [ "${MEH_MOCK_VERIFY_FAIL_TIMES:-0}" -gt 0 ]; then n=$(cat "$MEH_MOCK_VERIFY_COUNTER" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" >"$MEH_MOCK_VERIFY_COUNTER"; if [ "$n" -le "$MEH_MOCK_VERIFY_FAIL_TIMES" ]; then exit 1; fi; fi ;; esac' '[ "${MEH_MOCK_SSH_FAIL:-}" != 1 ]' >"$mock/ssh"
chmod +x "$mock"/*

source_image="$tmpd/FreeBSD-15.1-RELEASE-arm64-BASIC-CLOUDINIT.vhd"
uefi_code="$tmpd/edk2-aarch64-code.fd"
printf 'source image\n' >"$source_image"
printf 'firmware\n' >"$uefi_code"

rg -Fq 'ready_attempts=${MEH_QEMU_READY_ATTEMPTS:-7200}' "$script" || { echo 'LLVM build readiness window is too short' >&2; exit 1; }

state="$tmpd/state"
mkdir -m 755 "$state"
if PATH="$mock:$PATH" MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_MOCK_LOG="$tmpd/rejected.log" "$script" --state "$state" --source-image "$source_image" --uefi-code "$uefi_code" >/dev/null 2>&1; then
	echo 'accepted a state directory without mode 0700' >&2
	exit 1
fi
chmod 700 "$state"
touch "$state/stale"
if PATH="$mock:$PATH" MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_MOCK_LOG="$tmpd/rejected.log" "$script" --state "$state" --source-image "$source_image" --uefi-code "$uefi_code" >/dev/null 2>&1; then
	echo 'accepted a non-empty state directory' >&2
	exit 1
fi
rm "$state/stale"

source_digest=$(shasum -a 256 "$source_image" | awk '{print $1}')
PATH="$mock:$PATH" MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_MOCK_LOG="$tmpd/run.log" MEH_QEMU_READY_ATTEMPTS=1 "$script" --state "$state" --source-image "$source_image" --uefi-code "$uefi_code" >/dev/null
[ "$(shasum -a 256 "$source_image" | awk '{print $1}')" = "$source_digest" ] || { echo 'source image changed' >&2; exit 1; }
rg -q "^source image sha256: $source_digest$" "$state/source-image-sha256.txt" || { echo 'source image digest missing' >&2; exit 1; }
[ "$(mode_of "$state/freebsd-15.1-arm64-meh.qcow2")" = 444 ] || { echo 'prepared image is writable' >&2; exit 1; }
[ "$(mode_of "$state/meh-client-ed25519")" = 600 ] || { echo 'SSH private key permissions are unsafe' >&2; exit 1; }
rg -q '^meh-freebsd-arm64 public$' "$state/meh-known-hosts" || { echo 'host key was not pinned' >&2; exit 1; }
rg -q 'sed -i.bak s/quarterly/latest/ /etc/pkg/FreeBSD.conf' "$state/freebsd-nocloud-seed.iso" || { echo 'FreeBSD latest package repository is not selected' >&2; exit 1; }
rg -q 'pkg install -y bash cmake git sudo curl ripgrep llvm23' "$state/freebsd-nocloud-seed.iso" || { echo 'official LLVM 23 package install is missing from seed' >&2; exit 1; }
rg -q 'exec >/var/db/meh-provisioning.log 2>&1' "$state/freebsd-nocloud-seed.iso" || { echo 'provisioning log is not retained' >&2; exit 1; }
rg -q '#include <zlib.h>' "$tmpd/run.log" || { echo 'zlib prerequisite check missing' >&2; exit 1; }
rg -q '/usr/local/etc/rc.d/meh-freebsd-provision' "$state/freebsd-nocloud-seed.iso" || { echo 'FreeBSD boot provisioner is missing from seed' >&2; exit 1; }
rg -q '/etc/rc.conf.d/meh_freebsd_provision' "$state/freebsd-nocloud-seed.iso" || { echo 'FreeBSD boot provisioner is not enabled' >&2; exit 1; }
if rg -q '^  - default$' "$state/freebsd-nocloud-seed.iso"; then echo 'seed creates the insecure default account' >&2; exit 1; fi
if rg -q 'locked: true' "$state/freebsd-nocloud-seed.iso"; then echo 'seed disables public-key login for the validation account' >&2; exit 1; fi
rg -q 'accel=hvf' "$tmpd/run.log" || { echo 'QEMU did not require HVF' >&2; exit 1; }
rg -q 'HostKeyAlias=meh-freebsd-arm64' "$tmpd/run.log" || { echo 'SSH host key alias was not used' >&2; exit 1; }
rg -q 'test -f /var/db/meh-provisioning-failed' "$tmpd/run.log" || { echo 'provisioning failure was not detected' >&2; exit 1; }
rg -q 'cat /var/db/meh-provisioning.log' "$script" || { echo 'provisioning diagnostic was not captured' >&2; exit 1; }
rg -q 'test -f /var/db/meh-provisioned' "$tmpd/run.log" || { echo 'provisioning completion was not awaited' >&2; exit 1; }
rg -q 'test -x /usr/local/sbin/meh-freebsd-prerequisites' "$tmpd/run.log" || { echo 'package preparation was not verified' >&2; exit 1; }
rg -q 'guest-final-verification.log' "$script" || { echo 'final prerequisite diagnostics were not retained' >&2; exit 1; }
rg -q 'sudo /sbin/shutdown -p now' "$tmpd/run.log" || { echo 'guest was not shut down cleanly' >&2; exit 1; }

retry_state="$tmpd/retry-state"
mkdir -m 700 "$retry_state"
PATH="$mock:$PATH" MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_MOCK_LOG="$tmpd/retry.log" MEH_MOCK_VERIFY_FAIL_TIMES=1 MEH_MOCK_VERIFY_COUNTER="$tmpd/retry.counter" MEH_QEMU_READY_ATTEMPTS=1 "$script" --state "$retry_state" --source-image "$source_image" --uefi-code "$uefi_code" >/dev/null
[ -f "$retry_state/image-ready.txt" ] || { echo 'final verification retry did not recover' >&2; exit 1; }
[ "$(cat "$tmpd/retry.counter")" -ge 2 ] || { echo 'final verification did not retry' >&2; exit 1; }

failed_state="$tmpd/failed-state"
mkdir -m 700 "$failed_state"
if PATH="$mock:$PATH" MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_MOCK_LOG="$tmpd/failure.log" MEH_MOCK_SSH_FAIL=1 MEH_QEMU_READY_ATTEMPTS=1 "$script" --state "$failed_state" --source-image "$source_image" --uefi-code "$uefi_code" >/dev/null 2>&1; then
	echo 'accepted an unreachable guest' >&2
	exit 1
fi
[ -f "$failed_state/image-build-qemu.log" ] || { echo 'failure diagnostics were not retained in state' >&2; exit 1; }
[ "$(mode_of "$failed_state/image-build-qemu.log")" = 600 ] || { echo 'failure diagnostics are not protected' >&2; exit 1; }
echo 'FreeBSD ARM64 image builder validation: ok'
