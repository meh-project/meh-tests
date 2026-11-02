#!/bin/sh
# Build the immutable Ubuntu 26.04 ARM64 image used by local SEC-3 evidence.
set -eu

usage()
{
	cat <<'USAGE'
usage: build-sec3-linux-arm64-image.sh --state DIRECTORY [--memory MB]

DIRECTORY is an explicit, empty, operator-controlled state directory. It will
contain the image, cloud-init seed, SSH material and UEFI inputs; it must stay
outside the repository and have mode 0700.
USAGE
}

state=
memory=4096
ready_attempts=${MEH_QEMU_READY_ATTEMPTS:-180}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--state) state=${2:?missing state directory}; shift 2 ;;
		--memory) memory=${2:?missing memory}; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) usage >&2; exit 2 ;;
	esac
done

[ -n "$state" ] || { usage >&2; exit 2; }
case "$memory" in ''|*[!0-9]*|0) echo 'memory must be a positive integer' >&2; exit 2 ;; esac
case "$ready_attempts" in ''|*[!0-9]*|0) echo 'MEH_QEMU_READY_ATTEMPTS must be a positive integer' >&2; exit 2 ;; esac
if [ -e "$state" ] && [ ! -d "$state" ]; then echo "state is not a directory: $state" >&2; exit 2; fi
mkdir -p -m 700 "$state"
if [ -n "$(find "$state" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
	echo "state directory is not empty: $state" >&2
	exit 2
fi

[ "$(uname -s)" = Darwin ] || { echo 'Darwin is required to build the local ARM64 image' >&2; exit 2; }
case "$(uname -m)" in arm64|aarch64) ;; *) echo 'Apple Silicon ARM64 is required to build the image' >&2; exit 2 ;; esac
qemu_img=${MEH_QEMU_IMG:-qemu-img}
qemu_system=${MEH_QEMU_SYSTEM:-qemu-system-aarch64}
for command in "$qemu_img" "$qemu_system" curl hdiutil ssh ssh-keygen python3; do
	command -v "$command" >/dev/null || { echo "required command is unavailable: $command" >&2; exit 2; }
done
qemu_version=$("$qemu_system" --version | head -n 1)
case "$qemu_version" in *'11.1.1'*) ;; *) echo "QEMU 11.1.1 is required: $qemu_version" >&2; exit 2 ;; esac
if ! "$qemu_system" -accel help 2>&1 | tr ' ' '\n' | grep -qx hvf; then
	echo 'QEMU HVF acceleration is required; TCG fallback is not allowed' >&2
	exit 2
fi
qemu_share=${MEH_QEMU_FIRMWARE_DIR:-/opt/homebrew/share/qemu}
firmware_code="$qemu_share/edk2-aarch64-code.fd"
firmware_vars="$qemu_share/edk2-arm-vars.fd"
for path in "$firmware_code" "$firmware_vars"; do
	[ -f "$path" ] || { echo "missing QEMU 11.1.1 UEFI firmware: $path" >&2; exit 2; }
done

tmpd=$(mktemp -d "${TMPDIR:-/tmp}/meh-sec3-image.XXXXXX")
qemu_pid=0
cleanup()
{
	status=$?
	if [ "$qemu_pid" -ne 0 ]; then kill "$qemu_pid" 2>/dev/null || true; wait "$qemu_pid" 2>/dev/null || true; fi
	if [ "$status" -ne 0 ]; then cp "$tmpd/qemu.log" "$state/image-build-qemu.log" 2>/dev/null || true; fi
	rm -rf "$tmpd"
	if [ "$status" -ne 0 ]; then echo "SEC-3 image build failed; state retained in $state" >&2; fi
	exit "$status"
}
trap cleanup EXIT HUP INT TERM

release_base=https://cloud-images.ubuntu.com/releases/26.04/release
image_name=ubuntu-26.04-server-cloudimg-arm64.img
manifest="$tmpd/SHA256SUMS"
download="$tmpd/$image_name"
curl -fL --retry 3 "$release_base/SHA256SUMS" -o "$manifest"
curl -fL --retry 3 "$release_base/$image_name" -o "$download"
expected=$(awk -v name="$image_name" '{ file=$2; sub(/^\*/, "", file); if (file == name) print $1 }' "$manifest")
[ -n "$expected" ] || { echo "Ubuntu SHA-256 manifest lacks $image_name" >&2; exit 1; }
actual=$(shasum -a 256 "$download" | awk '{print $1}')
[ "$expected" = "$actual" ] || { echo 'Ubuntu image SHA-256 verification failed' >&2; exit 1; }

image="$state/ubuntu-26.04-sec3-arm64.qcow2"
client_key="$state/sec3-client-ed25519"
host_key="$state/sec3-guest-host-ed25519"
known_hosts="$state/sec3-known-hosts"
seed_dir="$tmpd/seed"
seed_iso="$state/sec3-seed.iso"
cp "$firmware_code" "$state/uefi-code.fd"
cp "$firmware_vars" "$state/uefi-vars.fd"
chmod 444 "$state/uefi-code.fd" "$state/uefi-vars.fd"
ssh-keygen -q -t ed25519 -N '' -f "$client_key"
ssh-keygen -q -t ed25519 -N '' -f "$host_key"
chmod 600 "$client_key" "$host_key"
sed 's/^/sec3-qemu-arm64 /' "$host_key.pub" >"$known_hosts"
chmod 600 "$known_hosts"
"$qemu_img" convert -O qcow2 "$download" "$image"
"$qemu_img" resize "$image" 16G

mkdir "$seed_dir"
IFS= read -r client_public <"$client_key.pub"
printf '%s\n' 'instance-id: sec3-arm64' 'local-hostname: sec3-arm64' >"$seed_dir/meta-data"
{
	printf '%s\n' '#cloud-config' 'users:' '  - default' '  - name: sec3' '    shell: /bin/bash' '    lock_passwd: true' '    sudo: "ALL=(root) NOPASSWD: /usr/bin/systemctl poweroff"' '    ssh_authorized_keys:' "      - $client_public" 'ssh_pwauth: false' 'disable_root: true' 'ssh_keys:' '  ed25519_private: |'
	sed 's/^/    /' "$host_key"
	printf '%s\n' '  ed25519_public: |'
	sed 's/^/    /' "$host_key.pub"
	printf '%s\n' 'package_update: true' 'packages:' '  - build-essential' '  - ca-certificates' '  - cmake' '  - curl' '  - git' '  - golang-go' '  - libcurl4-openssl-dev' '  - libssl-dev' '  - ninja-build' '  - openssh-server' '  - openssl' '  - pkg-config' '  - ripgrep' 'write_files:' '  - path: /usr/local/sbin/sec3-install-prerequisites' '    permissions: "0700"' '    content: |' '      #!/bin/sh' '      set -eu' '      apt-get update' '      DEBIAN_FRONTEND=noninteractive apt-get install -y curl libcurl4-openssl-dev libssl-dev ripgrep' '      curl -fsSL https://apt.llvm.org/llvm.sh -o /tmp/llvm.sh' '      chmod 700 /tmp/llvm.sh' '      /tmp/llvm.sh 23 all' '      case "$(/usr/lib/llvm-23/bin/llvm-config --version)" in 23.1.*) ;; *) exit 1 ;; esac' '      openssl list -tls1_3 -tls-groups | grep -Fq X25519MLKEM768' 'runcmd:' '  - [ /usr/local/sbin/sec3-install-prerequisites ]'
} >"$seed_dir/user-data"
hdiutil makehybrid -o "$seed_iso" -iso -joliet -default-volume-name cidata "$seed_dir" >/dev/null
chmod 600 "$seed_iso"

run_vars="$tmpd/uefi-vars.fd"
cp "$state/uefi-vars.fd" "$run_vars"
chmod u+w "$run_vars"
ssh_port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
"$qemu_system" -machine virt,accel=hvf -cpu host -m "$memory" -smp 4 -nographic \
	-drive "if=pflash,format=raw,readonly=on,file=$state/uefi-code.fd" \
	-drive "if=pflash,format=raw,file=$run_vars" \
	-drive "if=none,format=qcow2,file=$image,id=hd0" -device virtio-blk-device,drive=hd0 \
	-drive "if=none,file=$seed_iso,media=cdrom,readonly=on,id=seed" -device virtio-scsi-device -device scsi-cd,drive=seed \
	-netdev "user,id=net0,hostfwd=tcp:127.0.0.1:$ssh_port-:22" -device virtio-net-device,netdev=net0 \
	>"$tmpd/qemu.log" 2>&1 &
qemu_pid=$!
ssh_guest()
{
	ssh -o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
		-o "UserKnownHostsFile=$known_hosts" -o HostKeyAlias=sec3-qemu-arm64 \
		-i "$client_key" -p "$ssh_port" sec3@127.0.0.1 "$@"
}
ready=false
attempt=1
while [ "$attempt" -le "$ready_attempts" ]; do
	if ssh_guest true >/dev/null 2>&1; then ready=true; break; fi
	if ! kill -0 "$qemu_pid" 2>/dev/null; then echo 'image guest exited before SSH was ready' >&2; exit 1; fi
	sleep 1
	attempt=$((attempt + 1))
done
[ "$ready" = true ] || { echo 'image guest SSH readiness timed out' >&2; exit 1; }
ssh_guest 'set -eu; cloud-init status --wait; test -x /usr/lib/llvm-23/bin/llvm-config; /usr/lib/llvm-23/bin/llvm-config --version | grep "^23\.1\."; for command in go curl openssl; do command -v "$command"; done; openssl list -tls1_3 -tls-groups | grep -Fq X25519MLKEM768; sync; sudo /usr/bin/systemctl poweroff'
wait "$qemu_pid"
qemu_pid=0
chmod 444 "$image"
{
	printf 'ubuntu image sha256: %s\n' "$(shasum -a 256 "$image" | awk '{print $1}')"
	printf 'qemu: %s\n' "$qemu_version"
} >"$state/image-ready.txt"
chmod 600 "$state/image-ready.txt"
echo "SEC-3 ARM64 image ready in $state"
