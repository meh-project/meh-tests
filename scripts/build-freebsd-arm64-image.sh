#!/usr/bin/env bash
# Build an immutable FreeBSD ARM64 cloud image for local QEMU/HVF validation.
set -euo pipefail

usage() {
	cat <<'USAGE'
usage: build-freebsd-arm64-image.sh --state DIRECTORY --source-image IMAGE --uefi-code FILE [--memory MB]

DIRECTORY must already exist, be empty and have mode 0700. It receives the
prepared image, NoCloud seed and SSH material, so it must stay outside the
repository.
USAGE
}

fail() { echo "FreeBSD ARM64 image builder: $*" >&2; exit 2; }
mode_of() {
	stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}
sha256() {
	if command -v shasum >/dev/null; then
		shasum -a 256 "$1" | awk '{print $1}'
	else
		sha256sum "$1" | awk '{print $1}'
	fi
}

state=
source_image=
uefi_code=
memory=4096
smp=${MEH_QEMU_SMP:-6}
ready_attempts=${MEH_QEMU_READY_ATTEMPTS:-7200}
while [ "$#" -gt 0 ]; do
	case "$1" in
		--state) [ "$#" -gt 1 ] || fail 'missing state directory'; state=$2; shift 2 ;;
		--source-image) [ "$#" -gt 1 ] || fail 'missing source image'; source_image=$2; shift 2 ;;
		--uefi-code) [ "$#" -gt 1 ] || fail 'missing UEFI code'; uefi_code=$2; shift 2 ;;
		--memory) [ "$#" -gt 1 ] || fail 'missing memory size'; memory=$2; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) usage >&2; exit 2 ;;
	esac
done

[ -n "$state" ] || fail 'state directory is required'
[ -n "$source_image" ] || fail 'source image is required'
[ -n "$uefi_code" ] || fail 'UEFI code is required'
for value in "$memory" "$smp" "$ready_attempts"; do
	case "$value" in ''|*[!0-9]*|0) fail 'memory, vCPU count and readiness attempts must be positive integers' ;; esac
done
[ -d "$state" ] || fail "state directory does not exist: $state"
[ -z "$(find "$state" -mindepth 1 -maxdepth 1 -print -quit)" ] || fail 'state directory is not empty'
[ "$(mode_of "$state")" = 700 ] || fail 'state directory must have mode 0700'
[ -f "$source_image" ] || fail "missing source image: $source_image"
[ -f "$uefi_code" ] || fail "missing UEFI code: $uefi_code"

[ "$(uname -s)" = Darwin ] || fail 'Darwin is required to build the local ARM64 image'
case "$(uname -m)" in arm64|aarch64) ;; *) fail 'Apple Silicon ARM64 is required to build the image' ;; esac
qemu_img=${MEH_QEMU_IMG:-qemu-img}
qemu_system=${MEH_QEMU_SYSTEM:-qemu-system-aarch64}
for command in "$qemu_img" "$qemu_system" hdiutil ssh ssh-keygen python3; do
	command -v "$command" >/dev/null || fail "required command is unavailable: $command"
done
qemu_version=$("$qemu_system" --version | head -n 1)
case "$qemu_version" in *'11.1.1'*) ;; *) fail "QEMU 11.1.1 is required: $qemu_version" ;; esac
"$qemu_system" -accel help 2>&1 | tr ' ' '\n' | grep -qx hvf || fail 'QEMU HVF acceleration is required; TCG fallback is not allowed'

tmpd=$(mktemp -d "${TMPDIR:-/tmp}/meh-freebsd-image.XXXXXX")
qemu_pid=0
cleanup() {
	status=$?
	if [ "$qemu_pid" -ne 0 ]; then kill "$qemu_pid" 2>/dev/null || true; wait "$qemu_pid" 2>/dev/null || true; fi
	if [ "$status" -ne 0 ]; then
		cp "$tmpd/qemu.log" "$state/image-build-qemu.log" 2>/dev/null || true
		chmod 600 "$state/image-build-qemu.log" 2>/dev/null || true
		echo "FreeBSD ARM64 image build failed; diagnostics retained in $state" >&2
	fi
	rm -rf "$tmpd"
	exit "$status"
}
trap cleanup EXIT HUP INT TERM

source_digest=$(sha256 "$source_image")
printf 'source image sha256: %s\n' "$source_digest" >"$state/source-image-sha256.txt"
chmod 600 "$state/source-image-sha256.txt"

image="$state/freebsd-15.1-arm64-meh.qcow2"
client_key="$state/meh-client-ed25519"
host_key="$state/meh-guest-host-ed25519"
known_hosts="$state/meh-known-hosts"
seed_dir="$tmpd/seed"
seed_iso="$state/freebsd-nocloud-seed.iso"
state_uefi="$state/uefi-code.fd"
cp "$uefi_code" "$state_uefi"
chmod 444 "$state_uefi"
ssh-keygen -q -t ed25519 -N '' -f "$client_key"
ssh-keygen -q -t ed25519 -N '' -f "$host_key"
chmod 600 "$client_key" "$host_key"
sed 's/^/meh-freebsd-arm64 /' "$host_key.pub" >"$known_hosts"
chmod 600 "$known_hosts"
"$qemu_img" convert -O qcow2 "$source_image" "$image"
"$qemu_img" resize "$image" 32G

mkdir -m 700 "$seed_dir"
IFS= read -r client_public <"$client_key.pub"
printf '%s\n' 'instance-id: meh-freebsd-arm64' 'local-hostname: meh-freebsd-arm64' >"$seed_dir/meta-data"
{
	printf '%s\n' '#cloud-config' 'users:' '  - name: meh' '    groups: wheel' '    shell: /bin/sh' '    sudo: "ALL=(ALL) NOPASSWD: /sbin/shutdown"' '    ssh_authorized_keys:' "      - $client_public" 'ssh_pwauth: false' 'disable_root: true' 'ssh_keys:' '  ed25519_private: |'
	sed 's/^/    /' "$host_key"
	printf '%s\n' '  ed25519_public: |'
	sed 's/^/    /' "$host_key.pub"
	printf '%s\n' 'package_update: true' 'packages:' '  - bash' '  - cmake' '  - git' '  - sudo' '  - curl' '  - ripgrep' 'write_files:' '  - path: /usr/local/sbin/meh-install-llvm23' '    permissions: "0700"' '    content: |' '      #!/bin/sh' '      set -eu' '      exec >/var/db/meh-provisioning.log 2>&1' '      PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin' '      export PATH' '      sed -i.bak s/quarterly/latest/ /etc/pkg/FreeBSD.conf' '      pkg update -f' '      pkg install -y bash cmake git sudo curl ripgrep llvm23' '  - path: /usr/local/sbin/meh-freebsd-prerequisites' '    permissions: "0700"' '    content: |' '      #!/bin/sh' '      set -eu' '      test -x /usr/local/llvm23/bin/clang' '      test -x /usr/local/llvm23/bin/llvm-config' '      for tool in clang clang++ llvm-config llvm-ar llvm-ranlib lld ld.lld llc opt llvm-strip; do' '        ln -sf /usr/local/llvm23/bin/$tool /usr/local/bin/$tool' '      done' '      touch /var/db/meh-provisioned' '  - path: /usr/local/etc/rc.d/meh-freebsd-provision' '    permissions: "0755"' '    content: |' '      #!/bin/sh' '      # PROVIDE: meh_freebsd_provision' '      # REQUIRE: NETWORKING' '      # BEFORE: sshd' '      . /etc/rc.subr' '      name=meh_freebsd_provision' '      rcvar=meh_freebsd_provision_enable' '      start_cmd=meh_freebsd_provision_start' '      meh_freebsd_provision_start() {' '        test -f /var/db/meh-provisioned && return 0' '        if ! /usr/local/sbin/meh-install-llvm23; then' '          touch /var/db/meh-provisioning-failed' '          return 1' '        fi' '        if ! /usr/local/sbin/meh-freebsd-prerequisites; then' '          touch /var/db/meh-provisioning-failed' '          return 1' '        fi' '      }' '      load_rc_config "$name"' '      : ${meh_freebsd_provision_enable:=NO}' '      run_rc_command "$1"' '  - path: /etc/rc.conf.d/meh_freebsd_provision' '    permissions: "0644"' '    content: |' '      meh_freebsd_provision_enable="YES"'
} >"$seed_dir/user-data"
hdiutil makehybrid -o "$seed_iso" -iso -joliet -default-volume-name cidata "$seed_dir" >/dev/null
chmod 600 "$seed_iso"

ssh_port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
"$qemu_system" -machine virt,accel=hvf -cpu host -m "$memory" -smp "$smp" -nographic \
	-bios "$state_uefi" -drive "if=none,format=qcow2,file=$image,id=hd0" -device virtio-blk-device,drive=hd0 \
	-drive "if=none,file=$seed_iso,media=cdrom,readonly=on,id=seed" -device virtio-scsi-device -device scsi-cd,drive=seed \
	-netdev "user,id=net0,hostfwd=tcp:127.0.0.1:$ssh_port-:22" -device virtio-net-device,netdev=net0 \
	>"$tmpd/qemu.log" 2>&1 &
qemu_pid=$!
ssh_guest() {
	ssh -o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
		-o "UserKnownHostsFile=$known_hosts" -o HostKeyAlias=meh-freebsd-arm64 \
		-i "$client_key" -p "$ssh_port" meh@127.0.0.1 "$@"
}
ready=false
for ((attempt = 1; attempt <= ready_attempts; attempt++)); do
	if ssh_guest 'test -f /var/db/meh-provisioning-failed' >/dev/null 2>&1; then
		echo '--- guest provisioning log ---' >>"$tmpd/qemu.log"
		ssh_guest 'cat /var/db/meh-provisioning.log' >>"$tmpd/qemu.log" 2>&1 || true
		fail 'guest prerequisite provisioning failed'
	fi
	if ssh_guest 'test -f /var/db/meh-provisioned' >/dev/null 2>&1; then ready=true; break; fi
	kill -0 "$qemu_pid" 2>/dev/null || fail 'image guest exited before SSH was ready'
	sleep 1
done
[ "$ready" = true ] || fail 'image guest SSH readiness timed out'
verified=false
for verify_attempt in 1 2 3 4 5; do
	if ssh_guest 'set -eu; test -x /usr/local/sbin/meh-freebsd-prerequisites; for tool in cmake git clang llvm-config openssl; do command -v "$tool"; done; llvm-config --version | awk -F. "\$1 > 23 || (\$1 == 23 && \$2 >= 1) { ok=1 } END { exit !ok }"; printf "%s\n" "#include <openssl/ssl.h>" "#include <zlib.h>" "int main(void) { return 0; }" | clang -I/usr/local/include -L/usr/local/lib -x c - -o /tmp/meh-freebsd-prerequisites -lssl -lcrypto -lz; rm -f /tmp/meh-freebsd-prerequisites' >"$tmpd/guest-final-verification.log" 2>&1; then
		verified=true
		break
	fi
	sleep 5
done
if [ "$verified" != true ]; then
	cat "$tmpd/guest-final-verification.log" >>"$tmpd/qemu.log"
	fail 'guest final prerequisite verification failed'
fi
ssh_guest 'sync; sudo /sbin/shutdown -p now' >/dev/null 2>&1 || true
wait "$qemu_pid" || true
qemu_pid=0
[ "$(sha256 "$source_image")" = "$source_digest" ] || fail 'source image changed while provisioning'
chmod 444 "$image"
{
	printf 'freebsd image sha256: %s\n' "$(sha256 "$image")"
	printf 'qemu: %s\n' "$qemu_version"
} >"$state/image-ready.txt"
chmod 600 "$state/image-ready.txt"
echo "FreeBSD ARM64 image ready in $state"
