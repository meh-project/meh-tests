#!/bin/sh
# Run the complete SEC-3 matrix on a pinned native Linux x86-64 VPS.
set -eu

usage()
{
	cat <<'USAGE'
usage: sec3-linux-vps-preflight.sh --host HOST --ssh-user USER --reports DIRECTORY \
       [--ssh-key KEY --known-hosts FILE] [--port PORT] [--timeout SECONDS] [--profiles LIST] [--wycheproof-workers COUNT]

The checkout is streamed to a restrictive temporary directory on the target.
Only the completed reports are retrieved; the remote directory is removed. If
no key overrides are supplied, the current SSH configuration is used.
USAGE
}

host=
ssh_user=
ssh_key=
known_hosts=
reports=
port=22
timeout_seconds=5400
profiles=0,1,2,3,s
wycheproof_workers=2

while [ "$#" -gt 0 ]; do
	case "$1" in
		--host) host=${2:?missing host}; shift 2 ;;
		--ssh-user) ssh_user=${2:?missing SSH user}; shift 2 ;;
		--ssh-key) ssh_key=${2:?missing SSH key}; shift 2 ;;
		--known-hosts) known_hosts=${2:?missing known-hosts file}; shift 2 ;;
		--reports) reports=${2:?missing reports directory}; shift 2 ;;
		--port) port=${2:?missing port}; shift 2 ;;
		--timeout) timeout_seconds=${2:?missing timeout}; shift 2 ;;
		--profiles) profiles=${2:?missing profile list}; shift 2 ;;
		--wycheproof-workers) wycheproof_workers=${2:?missing Wycheproof worker count}; shift 2 ;;
		-h|--help) usage; exit 0 ;;
		*) usage >&2; exit 2 ;;
	esac
done

for value in "$host" "$ssh_user"; do
	[ -n "$value" ] || { usage >&2; exit 2; }
done
case "$host" in *[!A-Za-z0-9.-]*|.*|*.) echo 'host contains unsupported characters' >&2; exit 2 ;; esac
case "$port" in ''|*[!0-9]*|0|*[!0-9]*) echo 'port must be a positive integer' >&2; exit 2 ;; esac
case "$timeout_seconds" in ''|*[!0-9]*|0) echo 'timeout must be a positive integer' >&2; exit 2 ;; esac
case "$profiles" in ''|*[!0-3,s,]*) echo 'profiles must contain comma-separated 0, 1, 2, 3 or s values' >&2; exit 2 ;; esac
case "$wycheproof_workers" in ''|*[!0-9]*|0) echo 'Wycheproof worker count must be a positive integer' >&2; exit 2 ;; esac
if [ -n "$ssh_key" ] || [ -n "$known_hosts" ]; then
	[ -n "$ssh_key" ] && [ -n "$known_hosts" ] || { echo '--ssh-key and --known-hosts must be supplied together' >&2; exit 2; }
	for path in "$ssh_key" "$known_hosts"; do
		[ -f "$path" ] || { echo "missing file: $path" >&2; exit 2; }
	done
fi
if [ -e "$reports" ] && [ ! -d "$reports" ]; then echo "reports is not a directory: $reports" >&2; exit 2; fi
mkdir -p "$reports"
if [ -n "$(find "$reports" -mindepth 1 -maxdepth 1 -print -quit)" ]; then echo "reports directory is not empty: $reports" >&2; exit 2; fi

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
. "$root/scripts/bootstrap-lib.sh"
ssh_bin=${MEH_SSH:-ssh}
scp_bin=${MEH_SCP:-scp}
for command in "$ssh_bin" "$scp_bin" tar git; do
	command -v "$command" >/dev/null || { echo "required command is unavailable: $command" >&2; exit 2; }
done
git -C "$root" diff --quiet && git -C "$root" diff --cached --quiet || { echo 'checkout has uncommitted changes' >&2; exit 2; }
revision=$(git -C "$root" rev-parse HEAD)
git -C "$test_root" diff --quiet && git -C "$test_root" diff --cached --quiet || { echo "extended test checkout has uncommitted changes" >&2; exit 2; }
test_revision=$(git -C "$test_root" rev-parse HEAD)
bound=${MEH_TIMEOUT:-$(command -v gtimeout || command -v timeout || true)}
[ -n "$bound" ] || { echo 'timeout or gtimeout is required' >&2; exit 2; }
target="$ssh_user@$host"
remote_dir=

bounded_ssh()
{
	if [ -n "$ssh_key" ]; then
		"$bound" -k 15 "$timeout_seconds" "$ssh_bin" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
			-o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o TCPKeepAlive=yes \
			-o "UserKnownHostsFile=$known_hosts" -i "$ssh_key" -p "$port" "$target" "$@"
	else
		"$bound" -k 15 "$timeout_seconds" "$ssh_bin" -o BatchMode=yes -o StrictHostKeyChecking=yes \
			-o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o TCPKeepAlive=yes \
			-p "$port" "$target" "$@"
	fi
}
cleanup()
{
	status=$?
	if [ -n "$remote_dir" ]; then
		bounded_ssh "rm -rf -- '$remote_dir'" >/dev/null 2>&1 || true
	fi
	exit "$status"
}
trap cleanup EXIT HUP INT TERM

remote_dir=$(bounded_ssh "umask 077; mktemp -d /tmp/meh-sec3-vps.XXXXXX")
case "$remote_dir" in /tmp/meh-sec3-vps.[A-Za-z0-9]*) ;; *) echo 'remote temporary directory was unsafe' >&2; exit 1 ;; esac
case "$remote_dir" in *[!A-Za-z0-9._/-]*) echo 'remote temporary directory was unsafe' >&2; exit 1 ;; esac

prerequisites='set -eu; test "$(uname -s)" = Linux; test "$(uname -m)" = x86_64; export MEH_LLVM_PREFIX=/usr/lib/llvm-23; test -x "$MEH_LLVM_PREFIX/bin/llvm-config"; command -v go curl openssl; "$MEH_LLVM_PREFIX/bin/llvm-config" --version | grep "^23\\.1\\."; openssl list -tls1_3 -tls-groups 2>/dev/null | tr ":" "\\n" | grep -qx X25519MLKEM768'
if ! bounded_ssh "sh -lc '$prerequisites'"; then
	echo 'VPS must be Linux x86-64 with Go, curl, LLVM 23.1 and X25519MLKEM768 OpenSSL' >&2
	exit 1
fi

git -C "$root" archive --format=tar HEAD | bounded_ssh "mkdir '$remote_dir/source'; tar -C '$remote_dir/source' -xf -"
git -C "$test_root" archive --format=tar HEAD | bounded_ssh "mkdir '$remote_dir/meh-tests'; tar -C '$remote_dir/meh-tests' -xf -"
meh_bootstrap_archive "$root" | bounded_ssh "mkdir '$remote_dir/meh-bootstrap'; tar -C '$remote_dir/meh-bootstrap' -xf -"
remote_reports="$remote_dir/reports"
matrix="set -eu; cd '$remote_dir/source'; export MEH_COMPILER_ROOT=\$PWD; export MEH_TEST_ROOT='$remote_dir/meh-tests'; export MEH_SEC3_TEST_REVISION=$test_revision; export MEH_LLVM_PREFIX=/usr/lib/llvm-23; export MEH_BOOTSTRAP_ROOT=\$PWD/../meh-bootstrap; ../meh-bootstrap/start.sh; ../meh-bootstrap/mehc build mehc --static-runtime --static-stdlib --stdlib \$PWD/stdlib -o build/mehc-selfhost --force; MEHPROCS=1 MEH_SEC3_JOBS=1 MEH_SEC3_WYCHEPROOF_WORKERS=$wycheproof_workers MEH_SEC3_PROFILES=$profiles MEH_TEST_RUNTIME_ARGS='--runtime full' MEH_SEC3_REVISION=$revision MEH_SEC3_GUEST_ID=\"\$(uname -srm)\" MEH_SEC3_VPS_HOST=\"$host\" \"\$MEH_TEST_ROOT/security/sec3_matrix.sh\" ../meh-bootstrap/mehc build/mehc-selfhost '$remote_reports'"
printf '%s\n' "$matrix" | bounded_ssh 'sh -s'
scp_attempt=1
while [ "$scp_attempt" -le 3 ]; do
	if [ -n "$ssh_key" ]; then
		if "$bound" -k 15 "$timeout_seconds" "$scp_bin" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes \
			-o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o TCPKeepAlive=yes \
			-o "UserKnownHostsFile=$known_hosts" -i "$ssh_key" -P "$port" -r "$target:$remote_reports/." "$reports/"; then
			break
		fi
	else
		if "$bound" -k 15 "$timeout_seconds" "$scp_bin" -o BatchMode=yes -o StrictHostKeyChecking=yes \
			-o ServerAliveInterval=30 -o ServerAliveCountMax=3 -o TCPKeepAlive=yes \
			-P "$port" -r "$target:$remote_reports/." "$reports/"; then
			break
		fi
	fi
	if [ "$scp_attempt" -eq 3 ]; then
		echo 'failed to retrieve VPS reports after three attempts' >&2
		exit 1
	fi
	scp_attempt=$((scp_attempt + 1))
	sleep 2
done
[ -f "$reports/completed.txt" ] || { echo 'VPS did not return a complete SEC-3 report' >&2; exit 1; }
{
	printf 'host: %s\nssh user: %s\nport: %s\nprofiles: %s\nWycheproof workers: %s\n' "$host" "$ssh_user" "$port" "$profiles" "$wycheproof_workers"
} >"$reports/vps-environment.txt"
echo "VPS SEC-3 matrix passed; evidence: $reports"
