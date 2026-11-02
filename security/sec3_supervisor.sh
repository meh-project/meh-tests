#!/bin/sh
# Shared bounded process supervision for SEC-3 network fixtures.

sec3_wait_ready()
{
	sec3_pid=$1
	sec3_ready=$2
	sec3_log=$3
	sec3_i=0
	while [ "$sec3_i" -lt 250 ]; do
		if [ -s "$sec3_ready" ] && grep -Eq '^[0-9][0-9]*$' "$sec3_ready"; then
			SEC3_READY_PORT=$(cat "$sec3_ready")
			export SEC3_READY_PORT
			return 0
		fi
		if ! kill -0 "$sec3_pid" 2>/dev/null; then
			echo "server exited before readiness:" >&2
			cat "$sec3_log" >&2
			return 1
		fi
		sleep 0.02
		sec3_i=$((sec3_i + 1))
	done
	echo "server readiness timed out:" >&2
	cat "$sec3_log" >&2
	return 1
}

sec3_stop()
{
	if [ "${1:-0}" -ne 0 ]; then
		kill "$1" 2>/dev/null || true
		wait "$1" 2>/dev/null || true
	fi
}

sec3_free_port()
{
	# Portable allocator without python3: the counter file makes every call in
	# this process distinct, so a retry does not reuse a colliding port.
	sec3_port_file=${TMPDIR:-/tmp}/meh-sec3-port-$$
	sec3_port_count=$(cat "$sec3_port_file" 2>/dev/null || echo 0)
	sec3_port_count=$((sec3_port_count + 1))
	echo "$sec3_port_count" >"$sec3_port_file"
	awk -v pid=$$ -v count="$sec3_port_count" \
		'BEGIN { srand(pid * 4099 + count); print 20000 + int(rand() * 30000) }'
}

sec3_wait_tcp()
{
	sec3_pid=$1
	sec3_port=$2
	sec3_log=$3
	sec3_i=0
	while [ "$sec3_i" -lt 250 ]; do
		if nc -z -w 1 127.0.0.1 "$sec3_port" 2>/dev/null; then return 0; fi
		if ! kill -0 "$sec3_pid" 2>/dev/null; then
			echo "peer exited before readiness:" >&2
			cat "$sec3_log" >&2
			return 1
		fi
		sleep 0.02
		sec3_i=$((sec3_i + 1))
	done
	echo "peer readiness timed out:" >&2
	cat "$sec3_log" >&2
	return 1
}
