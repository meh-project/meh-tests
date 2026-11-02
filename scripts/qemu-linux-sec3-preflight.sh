#!/bin/sh
# Run the complete SEC-3 matrix in a local Apple Silicon Ubuntu ARM64 guest.
set -eu

usage()
{
	cat <<'USAGE'
usage: qemu-linux-sec3-preflight.sh --image IMAGE --seed FILE --uefi-code FILE --uefi-vars FILE \
       --ssh-user USER --ssh-key KEY --known-hosts FILE --reports DIRECTORY \
       [--host-key-alias NAME] [--memory MB] [--timeout SECONDS]

This command runs only on Darwin/ARM64 with QEMU HVF acceleration. It creates a
temporary qcow2 overlay and a temporary copy of the UEFI variables file.
USAGE
}

image=
seed=
uefi_code=
uefi_vars=
ssh_user=
ssh_key=
known_hosts=
reports=
host_key_alias=sec3-qemu-arm64
memory=4096
timeout_seconds=5400
ready_attempts=${MEH_QEMU_READY_ATTEMPTS:-180}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--image) image=${2:?missing image}; shift 2 ;;
		--seed) seed=${2:?missing cloud-init seed}; shift 2 ;;
		--uefi-code) uefi_code=${2:?missing UEFI code}; shift 2 ;;
		--uefi-vars) uefi_vars=${2:?missing UEFI variables}; shift 2 ;;
		--ssh-user) ssh_user=${2:?missing SSH user}; shift 2 ;;
		--ssh-key) ssh_key=${2:?missing SSH key}; shift 2 ;;
		--known-hosts) known_hosts=${2:?missing known-hosts file}; shift 2 ;;
		--reports) reports=${2:?missing reports directory}; shift 2 ;;
		--host-key-alias) host_key_alias=${2:?missing host-key alias}; shift 2 ;;
		--memory) memory=${2:?missing memory}; shift 2 ;;
		--timeout) timeout_seconds=${2:?missing timeout}; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) usage >&2; exit 2 ;;
	esac
done

case "$memory" in ''|*[!0-9]*|0) echo 'memory must be a positive integer' >&2; exit 2 ;; esac
case "$timeout_seconds" in ''|*[!0-9]*|0) echo 'timeout must be a positive integer' >&2; exit 2 ;; esac
case "$ready_attempts" in ''|*[!0-9]*|0) echo 'MEH_QEMU_READY_ATTEMPTS must be a positive integer' >&2; exit 2 ;; esac
case "$host_key_alias" in ''|*[!A-Za-z0-9._-]*) echo 'host-key alias contains unsupported characters' >&2; exit 2 ;; esac
for path in "$image" "$seed" "$uefi_code" "$uefi_vars" "$ssh_key" "$known_hosts"; do
	[ -f "$path" ] || { echo "missing file: $path" >&2; exit 2; }
done
if [ -e "$reports" ] && [ ! -d "$reports" ]; then echo "reports is not a directory: $reports" >&2; exit 2; fi
mkdir -p "$reports"
if [ -n "$(find "$reports" -mindepth 1 -maxdepth 1 -print -quit)" ]; then echo "reports directory is not empty: $reports" >&2; exit 2; fi

[ "$(uname -s)" = Darwin ] || { echo 'Darwin is required for the local ARM64 guest' >&2; exit 2; }
case "$(uname -m)" in arm64|aarch64) ;; *) echo 'Apple Silicon ARM64 is required for the local guest' >&2; exit 2 ;; esac

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
. "$root/scripts/bootstrap-lib.sh"
qemu_img=${MEH_QEMU_IMG:-qemu-img}
qemu_system=${MEH_QEMU_SYSTEM:-qemu-system-aarch64}
ssh_bin=${MEH_SSH:-ssh}
scp_bin=${MEH_SCP:-scp}
for command in "$qemu_img" "$qemu_system" "$ssh_bin" "$scp_bin" python3 git; do
	command -v "$command" >/dev/null || { echo "required command is unavailable: $command" >&2; exit 2; }
done
git -C "$root" diff --quiet && git -C "$root" diff --cached --quiet || { echo 'checkout has uncommitted changes' >&2; exit 2; }
revision=$(git -C "$root" rev-parse HEAD)
git -C "$test_root" diff --quiet && git -C "$test_root" diff --cached --quiet || { echo "extended test checkout has uncommitted changes" >&2; exit 2; }
test_revision=$(git -C "$test_root" rev-parse HEAD)
bound=${MEH_TIMEOUT:-$(command -v gtimeout || command -v timeout || true)}
[ -n "$bound" ] || { echo 'timeout or gtimeout is required' >&2; exit 2; }
qemu_version=$("$qemu_system" --version | head -n 1)
case "$qemu_version" in *'11.1.1'*) ;; *) echo "QEMU 11.1.1 is required: $qemu_version" >&2; exit 2 ;; esac
if ! "$qemu_system" -accel help 2>&1 | tr ' ' '\n' | grep -qx hvf; then
	echo 'QEMU HVF acceleration is required; TCG fallback is not allowed' >&2
	exit 2
fi

image_type()
{
	"$qemu_img" info --output=json "$image" | python3 -c 'import json, sys; print(json.load(sys.stdin)["format"])'
}
image_sha256()
{
	if command -v shasum >/dev/null; then shasum -a 256 "$1" | awk '{print $1}'; else sha256sum "$1" | awk '{print $1}'; fi
}
format=$(image_type)
[ -n "$format" ] || { echo "could not determine image format: $image" >&2; exit 2; }
image_digest=$(image_sha256 "$image")
ssh_port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
tmpd=$(mktemp -d "${TMPDIR:-/tmp}/meh-sec3-qemu.XXXXXX")
qemu_pid=0

cleanup()
{
	status=$?
	if [ "$qemu_pid" -ne 0 ]; then kill "$qemu_pid" 2>/dev/null || true; wait "$qemu_pid" 2>/dev/null || true; fi
	if [ "$status" -ne 0 ]; then
		cp "$tmpd/qemu.log" "$reports/qemu.log" 2>/dev/null || true
		echo "QEMU SEC-3 diagnostics retained in $reports (credentials, firmware variables and overlay omitted)" >&2
	fi
	rm -rf "$tmpd"
	exit "$status"
}
trap cleanup EXIT HUP INT TERM

overlay="$tmpd/guest.qcow2"
run_vars="$tmpd/uefi-vars.fd"
cp "$uefi_vars" "$run_vars"
chmod u+w "$run_vars"
"$qemu_img" create -q -f qcow2 -F "$format" -b "$image" "$overlay"
"$qemu_system" -machine virt,accel=hvf -cpu host -m "$memory" -smp 4 -nographic \
	-drive "if=pflash,format=raw,readonly=on,file=$uefi_code" \
	-drive "if=pflash,format=raw,file=$run_vars" \
	-drive "if=none,format=qcow2,file=$overlay,id=hd0" -device virtio-blk-device,drive=hd0 \
	-drive "if=none,file=$seed,media=cdrom,readonly=on,id=seed" -device virtio-scsi-device -device scsi-cd,drive=seed \
	-netdev "user,id=net0,hostfwd=tcp:127.0.0.1:$ssh_port-:22" -device virtio-net-device,netdev=net0 \
	>"$tmpd/qemu.log" 2>&1 &
qemu_pid=$!

target="$ssh_user@127.0.0.1"
ssh_guest()
{
	"$ssh_bin" -o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
		-o "UserKnownHostsFile=$known_hosts" -o "HostKeyAlias=$host_key_alias" \
		-i "$ssh_key" -p "$ssh_port" "$target" "$@"
}
ready=false
attempt=1
while [ "$attempt" -le "$ready_attempts" ]; do
	if ssh_guest true >/dev/null 2>&1; then ready=true; break; fi
	if ! kill -0 "$qemu_pid" 2>/dev/null; then echo 'guest exited before SSH was ready' >&2; exit 1; fi
	sleep 1
	attempt=$((attempt + 1))
done
[ "$ready" = true ] || { echo 'guest SSH readiness timed out' >&2; exit 1; }

guest_dir="/tmp/meh-sec3-$ssh_port"
guest_reports="/tmp/meh-sec3-reports-$ssh_port"
git -C "$root" archive --format=tar HEAD | ssh_guest "umask 077; mkdir '$guest_dir'; tar -C '$guest_dir' -xf -"
git -C "$test_root" archive --format=tar HEAD | ssh_guest "mkdir '$guest_dir/meh-tests'; tar -C '$guest_dir/meh-tests' -xf -"
meh_bootstrap_archive "$root" | ssh_guest "mkdir '$guest_dir/meh-bootstrap'; tar -C '$guest_dir/meh-bootstrap' -xf -"
guest_command="set -eu; export MEH_LLVM_PREFIX=/usr/lib/llvm-23; test -x \"\$MEH_LLVM_PREFIX/bin/llvm-config\"; for command in go curl openssl; do command -v \"\$command\"; done; \"\$MEH_LLVM_PREFIX/bin/llvm-config\" --version | grep '^23\\.1\\.'; openssl list -tls1_3 -tls-groups 2>/dev/null | grep -Fq X25519MLKEM768; cd '$guest_dir'; export MEH_COMPILER_ROOT=\$PWD; export MEH_TEST_ROOT=\$PWD/meh-tests; export MEH_SEC3_TEST_REVISION=$test_revision; export MEH_BOOTSTRAP_ROOT=\$PWD/meh-bootstrap; ./meh-bootstrap/start.sh; meh-bootstrap/mehc build mehc --static-runtime --static-stdlib --stdlib \$PWD/stdlib -o build/mehc-selfhost --force; MEHPROCS=1 MEH_SEC3_JOBS=1 MEH_SEC3_WYCHEPROOF_WORKERS=4 MEH_TEST_RUNTIME_ARGS='--runtime full' MEH_SEC3_REVISION=$revision MEH_SEC3_GUEST_ID=\"\$(uname -srm)\" MEH_SEC3_IMAGE_SHA256=$image_digest MEH_SEC3_QEMU_VERSION=\"$qemu_version\" \"\$MEH_TEST_ROOT/security/sec3_matrix.sh\" meh-bootstrap/mehc build/mehc-selfhost '$guest_reports'"
printf '%s\n' "$guest_command" | "$bound" -k 15 "$timeout_seconds" "$ssh_bin" -o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
	-o "UserKnownHostsFile=$known_hosts" -o "HostKeyAlias=$host_key_alias" -i "$ssh_key" -p "$ssh_port" "$target" 'sh -s'
"$bound" -k 15 "$timeout_seconds" "$scp_bin" -o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
	-o "UserKnownHostsFile=$known_hosts" -o "HostKeyAlias=$host_key_alias" -i "$ssh_key" -P "$ssh_port" \
	-r "$target:$guest_reports/." "$reports/"
[ -f "$reports/completed.txt" ] || { echo 'guest did not return a complete SEC-3 report' >&2; exit 1; }
image_digest_after=$(image_sha256 "$image")
[ "$image_digest" = "$image_digest_after" ] || { echo 'immutable backing image changed during preflight' >&2; exit 1; }
{
	printf 'architecture: arm64\nimage sha256 before: %s\nimage sha256 after: %s\nqemu: %s\n' "$image_digest" "$image_digest_after" "$qemu_version"
	printf 'host: '; uname -a
} >"$reports/qemu-environment.txt"
echo "QEMU SEC-3 matrix passed; evidence: $reports"
