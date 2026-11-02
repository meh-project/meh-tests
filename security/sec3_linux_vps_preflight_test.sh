#!/bin/sh
# Unit checks for VPS SEC-3 preflight validation without contacting a VPS.
set -eu

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
script="$test_root/scripts/sec3-linux-vps-preflight.sh"
tmpd=$(mktemp -d)
trap 'rm -rf "$tmpd"' EXIT HUP INT TERM
touch "$tmpd/key" "$tmpd/known-hosts"

if "$script" --host yog.monster --ssh-user orb --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/reports" --port nope >/dev/null 2>&1; then
	echo 'accepted an invalid SSH port' >&2
	exit 1
fi
mkdir "$tmpd/nonempty"
touch "$tmpd/nonempty/evidence"
if "$script" --host yog.monster --ssh-user orb --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/nonempty" >/dev/null 2>&1; then
	echo 'accepted a non-empty reports directory' >&2
	exit 1
fi

mock="$tmpd/mock"
mkdir "$mock"
printf '%s\n' '#!/bin/sh' 'printf "timeout %s\n" "$*" >>"$MEH_MOCK_LOG"' 'shift 3' 'exec "$@"' >"$mock/timeout"
printf '%s\n' '#!/bin/sh' 'printf "ssh %s\n" "$*" >>"$MEH_MOCK_LOG"' 'case "$*" in' '*"mktemp -d"*) echo /tmp/meh-sec3-vps.mock; exit 0 ;;' '*uname*) [ "${MEH_MOCK_ARCH_FAIL:-}" = 1 ] && exit 1; [ "${MEH_MOCK_TOOLCHAIN_FAIL:-}" = 1 ] && exit 1; exit 0 ;;' '*"tar -C"*) tar -tf - >>"$MEH_MOCK_LOG"; exit 0 ;;' '*"rm -rf"*) exit 0 ;;' '*"sh -s"*) cat >>"$MEH_MOCK_LOG"; exit 0 ;;' 'esac' 'exit 1' >"$mock/ssh"
printf '%s\n' '#!/bin/sh' 'printf "scp %s\n" "$*" >>"$MEH_MOCK_LOG"' 'for arg; do out=$arg; done; mkdir -p "$out"; touch "$out/completed.txt"' >"$mock/scp"
chmod +x "$mock"/*

if MEH_TIMEOUT="$mock/timeout" MEH_SSH="$mock/ssh" MEH_SCP="$mock/scp" MEH_MOCK_LOG="$tmpd/arch-fail.log" MEH_MOCK_ARCH_FAIL=1 \
	"$script" --host yog.monster --ssh-user orb --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/arch-fail" --timeout 1 >/dev/null 2>&1; then
	echo 'accepted a non-Linux/x86-64 VPS' >&2
	exit 1
fi
rg -q 'rm -rf' "$tmpd/arch-fail.log" || { echo 'failed VPS run did not clean its remote directory' >&2; exit 1; }

if MEH_TIMEOUT="$mock/timeout" MEH_SSH="$mock/ssh" MEH_SCP="$mock/scp" MEH_MOCK_LOG="$tmpd/toolchain-fail.log" MEH_MOCK_TOOLCHAIN_FAIL=1 \
	"$script" --host yog.monster --ssh-user orb --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/toolchain-fail" --timeout 1 >/dev/null 2>&1; then
	echo 'accepted a VPS without the required toolchain' >&2
	exit 1
fi
rg -q 'rm -rf' "$tmpd/toolchain-fail.log" || { echo 'toolchain failure did not clean its remote directory' >&2; exit 1; }

MEH_TIMEOUT="$mock/timeout" MEH_SSH="$mock/ssh" MEH_SCP="$mock/scp" MEH_MOCK_LOG="$tmpd/run.log" \
	"$script" --host yog.monster --ssh-user orb --ssh-key "$tmpd/key" --known-hosts "$tmpd/known-hosts" --reports "$tmpd/collected" --timeout 1 >/dev/null
rg -q 'timeout -k 15 1' "$tmpd/run.log" || { echo 'SSH calls were not bounded' >&2; exit 1; }
rg -q 'UserKnownHostsFile=' "$tmpd/run.log" || { echo 'VPS host key was not pinned' >&2; exit 1; }
rg -q 'ServerAliveInterval=30' "$tmpd/run.log" || { echo 'VPS SSH keepalives were not configured' >&2; exit 1; }
rg -q 'scp ' "$tmpd/run.log" || { echo 'VPS reports were not retrieved' >&2; exit 1; }
rg -q 'rm -rf' "$tmpd/run.log" || { echo 'successful VPS run did not clean its remote directory' >&2; exit 1; }
[ -f "$tmpd/collected/completed.txt" ] || { echo 'VPS report retrieval failed' >&2; exit 1; }
[ -f "$tmpd/collected/vps-environment.txt" ] || { echo 'VPS environment report missing' >&2; exit 1; }

MEH_TIMEOUT="$mock/timeout" MEH_SSH="$mock/ssh" MEH_SCP="$mock/scp" MEH_MOCK_LOG="$tmpd/default-key.log" \
	"$script" --host yog.monster --ssh-user orb --reports "$tmpd/default-key" --timeout 1 >/dev/null
if rg -q 'UserKnownHostsFile=| -i ' "$tmpd/default-key.log"; then
	echo 'default SSH configuration was overridden without an explicit key pair' >&2
	exit 1
fi
[ -f "$tmpd/default-key/completed.txt" ] || { echo 'default SSH configuration did not retrieve reports' >&2; exit 1; }
echo 'VPS SEC-3 preflight validation: ok'
# All three source roots must be staged, and the guest must use explicit roots.
rg -q '^mehc/' "$tmpd/run.log" || { echo 'compiler archive missing' >&2; exit 1; }
rg -q '^wycheproof/run.sh$' "$tmpd/run.log" || { echo 'extended test archive missing' >&2; exit 1; }
rg -q '^start.sh$' "$tmpd/run.log" || { echo 'bootstrap archive missing' >&2; exit 1; }
rg -q 'export MEH_COMPILER_ROOT=' "$tmpd/run.log" || { echo 'remote compiler root missing' >&2; exit 1; }
rg -q 'export MEH_TEST_ROOT=' "$tmpd/run.log" || { echo 'remote test root missing' >&2; exit 1; }
rg -q 'MEH_SEC3_TEST_REVISION=' "$tmpd/run.log" || { echo 'test revision missing' >&2; exit 1; }
