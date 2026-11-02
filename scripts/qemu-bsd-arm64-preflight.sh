#!/usr/bin/env bash
# Run the prepared FreeBSD ARM64 runtime evidence guest with QEMU/HVF.
set -euo pipefail

usage() {
	cat <<'USAGE'
usage: qemu-bsd-arm64-preflight.sh --reports DIRECTORY \
  --freebsd-image IMAGE --freebsd-efi UEFI --freebsd-ssh-user USER --freebsd-ssh-key KEY --freebsd-known-hosts FILE --freebsd-host-key-alias NAME \
  [--memory MB] [--timeout SECONDS]

Supply the complete FreeBSD guest input group.
USAGE
}
fail() { echo "qemu BSD ARM64 preflight: $*" >&2; exit 2; }
reports= memory=4096 smp=${MEH_QEMU_SMP:-6} ssh_connect_timeout=${MEH_SSH_CONNECT_TIMEOUT:-3} timeout_seconds=5400 ready_attempts=${MEH_QEMU_READY_ATTEMPTS:-180}
# The light gate includes one public HTTPS fetch, which needs outbound
# networking. Set MEH_BSD_FETCH=0 for a fully offline run, or override the
# policy explicitly with MEH_QEMU_NETWORK_RESTRICTION.
bsd_fetch=${MEH_BSD_FETCH:-1}
bsd_full=${MEH_BSD_FULL:-0}
network_restriction=${MEH_QEMU_NETWORK_RESTRICTION:-}
if [ -z "$network_restriction" ]; then
	if [ "$bsd_fetch" = "1" ]; then network_restriction=off; else network_restriction=on; fi
fi
for field in image efi ssh_user ssh_key known_hosts host_key_alias; do
	key=freebsd"_"$field; printf -v "$key" '%s' ''
done
while [ "$#" -gt 0 ]; do
	case "$1" in
		--reports) [ "$#" -gt 1 ] || fail 'missing reports directory'; reports=$2; shift 2 ;;
		--memory) [ "$#" -gt 1 ] || fail 'missing memory size'; memory=$2; shift 2 ;;
		--timeout) [ "$#" -gt 1 ] || fail 'missing timeout'; timeout_seconds=$2; shift 2 ;;
		--freebsd-image|--freebsd-efi|--freebsd-ssh-user|--freebsd-ssh-key|--freebsd-known-hosts|--freebsd-host-key-alias)
			[ "$#" -gt 1 ] || fail "missing value for $1"; key=$(printf '%s' "$1" | sed 's/^--//;s/-/_/g'); printf -v "$key" '%s' "$2"; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) usage >&2; exit 2 ;;
	esac
done
for value in "$memory" "$smp" "$ssh_connect_timeout" "$timeout_seconds" "$ready_attempts"; do case "$value" in ''|*[!0-9]*|0) fail 'memory, vCPU count, SSH timeout, timeout and readiness attempts must be positive integers' ;; esac; done
case "$network_restriction" in on|off) ;; *) fail 'MEH_QEMU_NETWORK_RESTRICTION must be on or off' ;; esac
[ -n "$reports" ] || fail 'reports directory is required'
guests=
for guest in freebsd; do
	provided=false
	for field in image efi ssh_user ssh_key known_hosts host_key_alias; do
		key=$guest"_"$field
		eval "value=\$$key"
		if [ -n "$value" ]; then provided=true; fi
	done
	[ "$provided" = true ] || continue
	for field in image efi ssh_key known_hosts; do key=$guest"_"$field; eval "path=\$$key"; [ -f "$path" ] || fail "missing $guest $field: $path"; done
	for field in ssh_user host_key_alias; do key=$guest"_"$field; eval "value=\$$key"; case "$value" in ''|*[!A-Za-z0-9._-]*) fail "$guest $field contains unsupported characters" ;; esac; done
	guests="$guests $guest"
done
[ -n "$guests" ] || fail 'the complete FreeBSD guest input group is required'
if [ -e "$reports" ] && [ ! -d "$reports" ]; then fail "reports is not a directory: $reports"; fi
mkdir -p "$reports"
chmod 700 "$reports"
[ -z "$(find "$reports" -mindepth 1 -maxdepth 1 -print -quit)" ] || fail 'reports directory is not empty'
[ "$(uname -s)" = Darwin ] || fail 'Darwin is required for local ARM64 guests'
case "$(uname -m)" in arm64|aarch64) ;; *) fail 'Apple Silicon ARM64 is required for local guests' ;; esac
test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
. "$root/scripts/bootstrap-lib.sh"
qemu_img=${MEH_QEMU_IMG:-qemu-img}; qemu_system=${MEH_QEMU_SYSTEM:-qemu-system-aarch64}; ssh_bin=${MEH_SSH:-ssh}; scp_bin=${MEH_SCP:-scp}
for command in "$qemu_img" "$qemu_system" "$ssh_bin" "$scp_bin" python3 git; do command -v "$command" >/dev/null || fail "required command is unavailable: $command"; done
bound=${MEH_TIMEOUT:-$(command -v gtimeout || command -v timeout || true)}
[ -n "$bound" ] || fail 'timeout or gtimeout is required'
revision=$(git -C "$root" rev-parse HEAD)
git -C "$test_root" diff --quiet && git -C "$test_root" diff --cached --quiet || { echo "extended test checkout has uncommitted changes" >&2; exit 2; }
test_revision=$(git -C "$test_root" rev-parse HEAD)
qemu_version=$("$qemu_system" --version | head -n 1)
case "$qemu_version" in *'11.1.1'*) ;; *) fail "QEMU 11.1.1 is required: $qemu_version" ;; esac
"$qemu_system" -accel help 2>&1 | tr ' ' '\n' | grep -qx hvf || fail 'QEMU HVF acceleration is required; TCG fallback is not allowed'
image_type() { "$qemu_img" info --output=json "$1" | python3 -c 'import json,sys; print(json.load(sys.stdin)["format"])'; }
image_sha256() { if command -v shasum >/dev/null; then shasum -a 256 "$1" | awk '{print $1}'; else sha256sum "$1" | awk '{print $1}'; fi; }
used_ssh_ports=
next_ssh_port() {
	while :; do
		candidate=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
		case " $used_ssh_ports " in *" $candidate "*) ;; *) ssh_port=$candidate; used_ssh_ports="$used_ssh_ports $candidate"; return ;; esac
	done
}
tmpd=$(mktemp -d "${TMPDIR:-/tmp}/meh-bsd-qemu.XXXXXX"); qemu_pid=0
cleanup() { status=$?; if [ "$status" -ne 0 ] && [ -f "$tmpd/freebsd-qemu.log" ]; then cp "$tmpd/freebsd-qemu.log" "$reports/freebsd-qemu.log" 2>/dev/null || true; chmod 600 "$reports/freebsd-qemu.log" 2>/dev/null || true; fi; if [ "$qemu_pid" -ne 0 ]; then kill "$qemu_pid" 2>/dev/null || true; wait "$qemu_pid" 2>/dev/null || true; fi; rm -rf "$tmpd"; exit "$status"; }
trap cleanup EXIT HUP INT TERM

run_guest() {
	guest=$1
	for field in image efi ssh_user ssh_key known_hosts host_key_alias; do key=$guest"_"$field; eval "$field=\$$key"; done
	report="$reports/$guest"; mkdir "$report"; chmod 700 "$report"
	format=$(image_type "$image"); [ -n "$format" ] || fail "could not determine $guest image format"
	digest_before=$(image_sha256 "$image"); overlay="$tmpd/$guest.qcow2"; next_ssh_port
	"$qemu_img" create -q -f qcow2 -F "$format" -b "$image" "$overlay"
	"$qemu_system" -machine virt,accel=hvf -cpu host -m "$memory" -smp "$smp" -nographic \
		-bios "$efi" -drive "if=none,format=qcow2,file=$overlay,id=hd0" -device virtio-blk-device,drive=hd0 \
		-netdev "user,restrict=$network_restriction,id=net0,hostfwd=tcp:127.0.0.1:$ssh_port-:22" -device virtio-net-device,netdev=net0 >"$tmpd/$guest-qemu.log" 2>&1 &
	qemu_pid=$!; target="$ssh_user@127.0.0.1"
	ssh_guest() { "$ssh_bin" -o BatchMode=yes -o "ConnectTimeout=$ssh_connect_timeout" -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$known_hosts" -o "HostKeyAlias=$host_key_alias" -i "$ssh_key" -p "$ssh_port" "$target" "$@"; }
	ready=false
	for ((attempt = 1; attempt <= ready_attempts; attempt++)); do
		if ssh_guest true >/dev/null 2>&1; then ready=true; break; fi
		kill -0 "$qemu_pid" 2>/dev/null || { echo "$guest guest exited before SSH was ready" >&2; return 1; }; sleep 1
	done
	[ "$ready" = true ] || { echo "$guest SSH readiness timed out" >&2; return 1; }
	guest_dir="/tmp/meh-bsd-$guest-$ssh_port"; guest_reports="/tmp/meh-bsd-reports-$guest-$ssh_port"
	# Transfer the worktree, not just the committed revision, while honouring
	# .gitignore. bsdtar's --exclude='./build' also drops bootstrap/v0/src/build, so
	# the file list comes from git instead.
	git -C "$root" ls-files -co --exclude-standard -z | tar -C "$root" --null -T - -cf - | ssh_guest "umask 077; mkdir '$guest_dir'; tar -C '$guest_dir' -xf -; git -C '$guest_dir' init -q"
	git -C "$test_root" archive --format=tar HEAD | ssh_guest "mkdir '$guest_dir/meh-tests'; tar -C '$guest_dir/meh-tests' -xf -"
meh_bootstrap_archive "$root" | ssh_guest "mkdir '$guest_dir/meh-bootstrap'; tar -C '$guest_dir/meh-bootstrap' -xf -"
	if ! "$bound" -k 15 "$timeout_seconds" "$ssh_bin" -o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$known_hosts" -o "HostKeyAlias=$host_key_alias" -i "$ssh_key" -p "$ssh_port" "$target" 'sh -s' >"$report/run.log" 2>&1 <<EOF
set -eu
for tool in cmake clang llvm-config openssl; do command -v "\$tool"; done
llvm_version=\$(llvm-config --version)
printf '%s\n' "\$llvm_version" | awk -F. '\$1 > 23 || (\$1 == 23 && \$2 >= 1) { ok=1 } END { exit !ok }'
printf '%s\n' '#include <openssl/ssl.h>' '#include <zlib.h>' 'int main(void) { return 0; }' | clang -x c - -o /tmp/meh-bsd-prerequisites -lssl -lcrypto -lz
rm -f /tmp/meh-bsd-prerequisites
mkdir '$guest_reports'
{ printf 'bsd: '; uname -srm; printf 'cmake: '; cmake --version | head -n 1; printf 'clang: '; clang --version | head -n 1; printf 'llvm: '; llvm-config --version; printf 'openssl: '; openssl version; printf 'zlib: available\n'; printf 'revision: %s\ntest revision: %s\n' '$revision' '$test_revision'; } >'$guest_reports/environment.txt'
cd '$guest_dir'
export MEH_COMPILER_ROOT="\$PWD"
export MEH_TEST_ROOT="\$PWD/meh-tests"
export MEH_SEC3_TEST_REVISION='$test_revision'
export MEH_LLVM_PREFIX=/usr/local/llvm23
export MEH_MODULE_CACHE='$guest_dir/module-cache'
export MEH_CACHE_DIR='$guest_dir/build-cache'
export MEH_ARENA_REPORT_DIR='$guest_reports/arena'
export MEH_BOOTSTRAP_ROOT="\$PWD/meh-bootstrap"
./meh-bootstrap/start.sh
meh-bootstrap/mehc build mehc --static-runtime --static-stdlib --stdlib '$guest_dir/stdlib' -o build/mehc-selfhost --force
MEH_BSD_FETCH='$bsd_fetch' "\$MEH_TEST_ROOT/toolchain/bsd_smoke_test.sh" build/mehc-selfhost
if [ '$bsd_full' = '1' ]; then
	"\$MEH_TEST_ROOT/toolchain/stage2_runtime_acceptance_test.sh" meh-bootstrap/mehc
	tests/toolchain/syscall_metadata_test.sh build/mehc-selfhost
	tests/concurrency/coro_arena_stress_test.sh build/mehc-selfhost
	tests/memory/run.sh build/mehc-selfhost
fi
touch '$guest_reports/completed.txt'
EOF
	then
		"$scp_bin" -o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$known_hosts" -o "HostKeyAlias=$host_key_alias" -i "$ssh_key" -P "$ssh_port" -r "$target:$guest_reports/." "$report/" >/dev/null 2>&1 || true
		cp "$tmpd/$guest-qemu.log" "$report/qemu.log" 2>/dev/null || true
		find "$report" -type f -exec chmod 600 {} + 2>/dev/null || true
		find "$report" -type d -exec chmod 700 {} + 2>/dev/null || true
		echo "$guest validation failed; see $report/run.log" >&2
		return 1
	fi
	"$scp_bin" -o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=$known_hosts" -o "HostKeyAlias=$host_key_alias" -i "$ssh_key" -P "$ssh_port" -r "$target:$guest_reports/." "$report/"
	cp "$tmpd/$guest-qemu.log" "$report/qemu.log"
	find "$report" -type f -exec chmod 600 {} +
	find "$report" -type d -exec chmod 700 {} +
	[ -f "$report/completed.txt" ] || { echo "$guest did not return completed.txt" >&2; return 1; }
	[ -f "$report/environment.txt" ] || { echo "$guest did not return environment.txt" >&2; return 1; }
	digest_after=$(image_sha256 "$image"); [ "$digest_before" = "$digest_after" ] || { echo "$guest backing image changed during preflight" >&2; return 1; }
	{ printf 'architecture: arm64\n'; printf 'qemu: %s\n' "$qemu_version"; printf 'image sha256 before: %s\n' "$digest_before"; printf 'image sha256 after: %s\n' "$digest_after"; } >>"$report/environment.txt"
	kill "$qemu_pid" 2>/dev/null || true; wait "$qemu_pid" 2>/dev/null || true; qemu_pid=0
}
for guest in $guests; do run_guest "$guest"; done
echo "BSD ARM64 QEMU validation passed; evidence: $reports"
