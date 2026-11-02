#!/usr/bin/env bash
set -euo pipefail
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
script="$test_root/scripts/qemu-bsd-arm64-preflight.sh"
tmpd=$(mktemp -d)
trap 'rm -rf "$tmpd"' EXIT HUP INT TERM
mock="$tmpd/mock"
mkdir "$mock"
for field in image efi key known-hosts; do touch "$tmpd/freebsd.$field"; done
args=(--freebsd-image "$tmpd/freebsd.image" --freebsd-efi "$tmpd/freebsd.efi" --freebsd-ssh-user meh --freebsd-ssh-key "$tmpd/freebsd.key" --freebsd-known-hosts "$tmpd/freebsd.known-hosts" --freebsd-host-key-alias meh-freebsd-arm64)
if "$script" --reports "$tmpd/reports" "${args[@]}" --freebsd-host-key-alias 'unsafe alias' >/dev/null 2>&1; then echo 'accepted unsafe host-key alias' >&2; exit 1; fi
if "$script" --reports "$tmpd/missing" >/dev/null 2>&1; then echo 'accepted missing inputs' >&2; exit 1; fi
mkdir "$tmpd/nonempty"; touch "$tmpd/nonempty/evidence"
if "$script" --reports "$tmpd/nonempty" "${args[@]}" >/dev/null 2>&1; then echo 'accepted non-empty reports' >&2; exit 1; fi
{ echo '#!/bin/sh'; echo 'case "$1" in -s) echo Darwin ;; -m) echo arm64 ;; esac'; } >"$mock/uname"
{ echo '#!/bin/sh'; echo "if [ \"\$1\" = info ]; then echo '{\"format\":\"qcow2\"}'; exit 0; fi"; echo 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"'; echo 'last=; for arg; do last=$arg; done; touch "$last"'; } >"$mock/qemu-img"
{ echo '#!/bin/sh'; echo 'case "$1" in --version) echo "QEMU emulator version 11.1.1"; exit 0 ;; -accel) [ "$MEH_MOCK_NO_HVF" = 1 ] || echo hvf; exit 0 ;; esac'; echo 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"'; echo 'while :; do sleep 1; done'; } >"$mock/qemu-system-aarch64"
{ echo '#!/bin/sh'; echo 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"'; echo 'case "$*" in *" true") exit 0 ;; *"tar -C"*) tar -tf - >>"$MEH_MOCK_LOG"; exit 0 ;; *"sh -s"*) cat >>"$MEH_MOCK_LOG"; exit 0 ;; esac'; echo 'exit 1'; } >"$mock/ssh"
{ echo '#!/bin/sh'; echo 'printf "%s\n" "$@" >>"$MEH_MOCK_LOG"'; echo 'for arg; do output=$arg; done'; echo 'mkdir -p "$output"; touch "$output/completed.txt" "$output/environment.txt"'; } >"$mock/scp"
chmod +x "$mock"/*
if PATH="$mock:$PATH" MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_SSH="$mock/ssh" MEH_SCP="$mock/scp" MEH_MOCK_LOG="$tmpd/no-hvf.log" MEH_MOCK_NO_HVF=1 "$script" --reports "$tmpd/reports" "${args[@]}" >/dev/null 2>&1; then echo 'accepted QEMU without HVF' >&2; exit 1; fi
before=$(shasum -a 256 "$tmpd/freebsd.image")
PATH="$mock:$PATH" MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_SSH="$mock/ssh" MEH_SCP="$mock/scp" MEH_MOCK_LOG="$tmpd/run.log" MEH_QEMU_READY_ATTEMPTS=1 "$script" --reports "$tmpd/reports" "${args[@]}" --timeout 1 >/dev/null
after=$(shasum -a 256 "$tmpd/freebsd.image")
[ "$before" = "$after" ] || { echo 'backing image changed' >&2; exit 1; }
[ "$(rg -cx -- '-b' "$tmpd/run.log")" -eq 1 ] || { echo 'missing backed overlay' >&2; exit 1; }
[ "$(rg -c 'accel=hvf' "$tmpd/run.log")" -eq 1 ] || { echo 'HVF not required for the guest' >&2; exit 1; }
[ "$(rg -c 'hostfwd=tcp:127.0.0.1:' "$tmpd/run.log")" -eq 1 ] || { echo 'missing SSH forwarding' >&2; exit 1; }
[ "$(rg -c 'user,restrict=off,id=net0' "$tmpd/run.log")" -eq 1 ] || { echo 'public fetch did not enable outbound networking' >&2; exit 1; }
[ "$(rg -c 'HostKeyAlias=meh-freebsd-arm64' "$tmpd/run.log")" -ge 1 ] || { echo 'host keys not pinned' >&2; exit 1; }
[ "$(rg -c 'tar -C' "$tmpd/run.log")" -eq 3 ] || { echo 'compiler, extended tests and bootstrap sources not transferred' >&2; exit 1; }
[ -f "$tmpd/reports/freebsd/completed.txt" ] || { echo 'missing FreeBSD completion marker' >&2; exit 1; }
[ -f "$tmpd/reports/freebsd/run.log" ] || { echo 'missing FreeBSD run log' >&2; exit 1; }
rg -q '^qemu: .*11.1.1' "$tmpd/reports/freebsd/environment.txt" || { echo 'missing QEMU report' >&2; exit 1; }
rg -q '^image sha256 after: ' "$tmpd/reports/freebsd/environment.txt" || { echo 'missing image digest' >&2; exit 1; }
overlay=$(sed -n 's/.*file=\([^,]*\),id=hd0.*/\1/p' "$tmpd/run.log" | rg '/freebsd\.qcow2$')
[ ! -e "$overlay" ] || { echo 'temporary overlay was not removed' >&2; exit 1; }
for sensitive in "$tmpd/freebsd.efi" "$tmpd/freebsd.key" "$tmpd/freebsd.known-hosts"; do if rg -Fq "$sensitive" "$tmpd/reports"; then echo 'sensitive input leaked into reports' >&2; exit 1; fi; done
PATH="$mock:$PATH" MEH_QEMU_IMG="$mock/qemu-img" MEH_QEMU_SYSTEM="$mock/qemu-system-aarch64" MEH_SSH="$mock/ssh" MEH_SCP="$mock/scp" MEH_MOCK_LOG="$tmpd/offline.log" MEH_QEMU_READY_ATTEMPTS=1 MEH_BSD_FETCH=0 "$script" --reports "$tmpd/offline-reports" "${args[@]}" --timeout 1 >/dev/null
[ -f "$tmpd/offline-reports/freebsd/completed.txt" ] || { echo 'offline invocation did not complete' >&2; exit 1; }
[ "$(rg -c 'user,restrict=on,id=net0' "$tmpd/offline.log")" -eq 1 ] || { echo 'offline run did not restrict networking' >&2; exit 1; }
echo 'FreeBSD ARM64 QEMU preflight validation: ok'
# All three source roots must be staged, and the guest must use explicit roots.
rg -q '^mehc/' "$tmpd/run.log" || { echo 'compiler archive missing' >&2; exit 1; }
rg -q '^wycheproof/run.sh$' "$tmpd/run.log" || { echo 'extended test archive missing' >&2; exit 1; }
rg -q '^start.sh$' "$tmpd/run.log" || { echo 'bootstrap archive missing' >&2; exit 1; }
rg -q 'export MEH_COMPILER_ROOT=' "$tmpd/run.log" || { echo 'remote compiler root missing' >&2; exit 1; }
rg -q 'export MEH_TEST_ROOT=' "$tmpd/run.log" || { echo 'remote test root missing' >&2; exit 1; }
rg -q 'MEH_SEC3_TEST_REVISION=' "$tmpd/run.log" || { echo 'test revision missing' >&2; exit 1; }
