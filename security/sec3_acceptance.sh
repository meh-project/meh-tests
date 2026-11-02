#!/bin/sh
# Run the reproducible SEC-3 security regression and interoperability subset.
set -eu

if [ "$#" -ne 3 ]; then
	echo "usage: $0 BOOTSTRAP_COMPILER SELFHOST_COMPILER OUTPUT_DIRECTORY" >&2
	exit 2
fi

test_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$test_root/scripts/roots.sh"
bootstrap=$1
selfhost=$2
output=$3
selfhost_runtime_args=${MEH_TEST_RUNTIME_ARGS:-}
bootstrap_runtime_args=${MEH_SEC3_BOOTSTRAP_ARGS:-}
selfhost_profile_args=${MEH_SEC3_SELFHOST_ARGS:-}
# The bootstrap compiler lives in an external checkout, whose frozen stdlib does not
# exist, so every fixture build must select the checkout standard library
# explicitly. The self-hosted compiler resolves it by itself, but passing the
# same flag keeps both profiles identical.
parallel_jobs=${MEH_SEC3_JOBS:-5}

case $parallel_jobs in
	''|*[!0-9]*|0) echo "MEH_SEC3_JOBS must be a positive integer" >&2; exit 2 ;;
esac

for compiler in "$bootstrap" "$selfhost"; do
	[ -x "$compiler" ] || { echo "compiler is not executable: $compiler" >&2; exit 2; }
done
if [ -e "$output" ] && [ ! -d "$output" ]; then
	echo "output is not a directory: $output" >&2
	exit 2
fi
mkdir -p "$output"
if [ -n "$(find "$output" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
	echo "output directory is not empty: $output" >&2
	exit 2
fi
output=$(CDPATH= cd -- "$output" && pwd)
revision=${MEH_SEC3_REVISION:-}
if [ -z "$revision" ]; then revision=$(git -C "$root" rev-parse HEAD 2>/dev/null || echo unavailable); fi

{
	printf 'revision: %s\n' "$revision"
	printf 'test revision: %s\n' "${MEH_SEC3_TEST_REVISION:-$(git -C "$test_root" rev-parse HEAD 2>/dev/null || echo unavailable)}"
	printf 'system: '; uname -a
	printf 'llvm: '; (llvm-config --version 2>/dev/null || echo unavailable)
	printf 'go: '; (go version 2>/dev/null || echo unavailable)
	printf 'openssl: '; (openssl version 2>/dev/null || echo unavailable)
	printf 'bootstrap: %s\nselfhost: %s\n' "$bootstrap" "$selfhost"
	printf 'bootstrap arguments: %s\nselfhost arguments: %s\n' "$bootstrap_runtime_args" "$selfhost_runtime_args $selfhost_profile_args"
	printf 'parallel jobs: %s\n' "$parallel_jobs"
	for name in MEH_SEC3_PROFILE MEH_SEC3_GUEST_ID MEH_SEC3_IMAGE_SHA256 MEH_SEC3_QEMU_VERSION MEH_SEC3_VPS_HOST; do
		value=$(printenv "$name" 2>/dev/null || true)
		[ -z "$value" ] || printf '%s: %s\n' "$name" "$value"
	done
	printf 'started: '; date -u '+%Y-%m-%dT%H:%M:%SZ'
} >"$output/environment.txt"

run()
{
	run_name=$1
	shift
	log="$output/$run_name.log"
	echo "start: $run_name"
	if "$@" >"$log" 2>&1; then
		echo "pass: $run_name"
		return 0
	fi
	echo "failed: $run_name (log: $log)" >&2
	tail -120 "$log" >&2 || true
	return 1
}

run_meh_fixture()
{
	fixture_name=$1
	compiler=$2
	fixture=$3
	runtime_args=$4
	fixture_workers=$5
	shift 5
	work="$output/$fixture_name-work"
	log="$output/$fixture_name.log"
	mkdir -p "$work"
	source="$work/fixture.meh"
	cp "$fixture" "$source"
	{
		printf '\nfn main()\n{\n\tfailures = 0\n'
		for test_name in "$@"; do
			printf '\tt = new test.Tester\n\t%s(t)\n' "$test_name"
			printf '\tfailures = failures + t.summary("%s")\n' "$test_name"
		done
		printf '\texit(failures)\n}\n'
	} >>"$source"
	echo "start: $fixture_name"
	# MEH_TEST_RUNTIME_ARGS is intentionally split like the existing toolchain
	# scripts; it carries compiler flags such as --runtime full.
	if  MEH_CACHE_DIR="$work/cache" "$compiler" build --stdlib "$root/stdlib" $runtime_args \
		"$source" -o "$work/fixture" --force >"$log" 2>&1 &&
		MEHPROCS="${MEHPROCS:-$fixture_workers}" "$work/fixture" >>"$log" 2>&1; then
		echo "pass: $fixture_name"
		return 0
	fi
	echo "failed: $fixture_name (log: $log)" >&2
	tail -120 "$log" >&2 || true
	return 1
}

job_pids=""
job_names=""
job_count=0
job_failures=0

reap_job()
{
	set -- $job_pids
	reap_pid=$1
	set -- $job_names
	reap_name=$1
	if ! wait "$reap_pid"; then
		echo "failed job: $reap_name" >&2
		job_failures=$((job_failures + 1))
	fi
	if [ "$job_count" -eq 1 ]; then
		job_pids=""
		job_names=""
	else
		job_pids=${job_pids#* }
		job_names=${job_names#* }
	fi
	job_count=$((job_count - 1))
}

queue_job()
{
	queue_name=$1
	shift
	( "$@" ) &
	queue_pid=$!
	job_pids="$job_pids $queue_pid"
	job_names="$job_names $queue_name"
	job_pids=${job_pids# }
	job_names=${job_names# }
	job_count=$((job_count + 1))
	if [ "$job_count" -ge "$parallel_jobs" ]; then reap_job; fi
}

queue_profile()
{
	profile_name=$1
	profile_compiler=$2
	runtime_args=$3
	compiler_kind=""
	parser_kind=asan
	parser_label="$profile_name-parser-asan"
	if [ "$profile_name" = selfhost ]; then
		compiler_kind=selfhost
		parser_kind=plain
		parser_label="$profile_name-parser"
	fi
	queue_job "$profile_name-compiler-regressions" run "$profile_name-compiler-regressions" \
		env MEH_TEST_RUNTIME_ARGS="$runtime_args" bash "$root/tests/security/compiler_regressions.sh" "$profile_compiler" "$compiler_kind"
	queue_job "$parser_label" run "$parser_label" env MEH_TEST_RUNTIME_ARGS="$runtime_args" \
		"$test_root/security/parser_fuzz_test.sh" "$profile_compiler" "$parser_kind"
	queue_job "$profile_name-crypto" run_meh_fixture "$profile_name-crypto" "$profile_compiler" "$root/tests/toolchain/cryptopkg.meh" "$runtime_args" 4 \
		testP256PrivateVector testCrypto
	queue_job "$profile_name-rsa-signing" run "$profile_name-rsa-signing" \
		env MEH_TEST_RUNTIME_ARGS="$runtime_args" sh "$root/tests/toolchain/rsasign_test.sh" "$profile_compiler"
	queue_job "$profile_name-mldsa-44-87" run_meh_fixture "$profile_name-mldsa-44-87" "$profile_compiler" "$root/tests/toolchain/mldsavariants.meh" "$runtime_args" 2 testMLDSAVariants
	queue_job "$profile_name-mldsa-65" run_meh_fixture "$profile_name-mldsa-65" "$profile_compiler" "$root/tests/toolchain/mldsapkg.meh" "$runtime_args" 2 testMLDSApkg
	queue_job "$profile_name-mlkem-768" run_meh_fixture "$profile_name-mlkem-768" "$profile_compiler" "$root/tests/toolchain/mlkem768pkg.meh" "$runtime_args" 2 testMLKEM768pkg
	queue_job "$profile_name-mlkem-1024" run_meh_fixture "$profile_name-mlkem-1024" "$profile_compiler" "$root/tests/toolchain/mlkempkg.meh" "$runtime_args" 2 testMLKEMpkg
	queue_job "$profile_name-http2" run_meh_fixture "$profile_name-http2" "$profile_compiler" "$root/tests/toolchain/http2pkg.meh" "$runtime_args" 2 testHTTP2
	queue_job "$profile_name-http2-security" run_meh_fixture "$profile_name-http2-security" "$profile_compiler" "$root/tests/toolchain/http2pkg.meh" "$runtime_args" 2 testHTTP2Security
	queue_job "$profile_name-huffman-bounds" run_meh_fixture "$profile_name-huffman-bounds" "$profile_compiler" "$root/tests/toolchain/http2pkg.meh" "$runtime_args" 2 testHuffmanBounds
	queue_job "$profile_name-x509-constraints" run "$profile_name-x509-constraints" env MEH_TEST_RUNTIME_ARGS="$runtime_args" bash "$root/tests/toolchain/x509_constraints_test.sh" "$profile_compiler"
	queue_job "$profile_name-tls-certificates" run "$profile_name-tls-certificates" env MEH_TEST_RUNTIME_ARGS="$runtime_args" "$test_root/toolchain/tls_certificate_verification_test.sh" "$profile_compiler"
	queue_job "$profile_name-go-http2" run "$profile_name-go-http2" env MEH_TEST_RUNTIME_ARGS="$runtime_args" "$test_root/toolchain/sec3_go_http2_interop_test.sh" "$profile_compiler"
	queue_job "$profile_name-http2-tls" run "$profile_name-http2-tls" env MEH_TEST_RUNTIME_ARGS="$runtime_args" "$test_root/toolchain/http2_tls_interop_test.sh" "$profile_compiler"
	queue_job "$profile_name-tls-openssl" run "$profile_name-tls-openssl" env MEH_TEST_RUNTIME_ARGS="$runtime_args" "$test_root/toolchain/sec3_openssl_interop_test.sh" "$profile_compiler"
	queue_job "$profile_name-tls-pq" run "$profile_name-tls-pq" env MEH_TEST_RUNTIME_ARGS="$runtime_args" "$test_root/toolchain/tls_pq_interop_test.sh" "$profile_compiler"
	queue_job "$profile_name-tls-client-auth" run "$profile_name-tls-client-auth" env MEH_TEST_RUNTIME_ARGS="$runtime_args" sh "$test_root/toolchain/tls_client_auth_test.sh" "$profile_compiler"
	queue_job "$profile_name-tls-client-auth-rejections" run "$profile_name-tls-client-auth-rejections" env MEH_TEST_RUNTIME_ARGS="$runtime_args" sh "$test_root/toolchain/tls_client_auth_negative_test.sh" "$profile_compiler"
	queue_job "$profile_name-public-h2" run "$profile_name-public-h2" env MEH_TEST_RUNTIME_ARGS="$runtime_args" "$test_root/toolchain/sec3_public_h2_probe_test.sh" "$profile_compiler"
	queue_job "$profile_name-platform-tls-roots" run "$profile_name-platform-tls-roots" env MEH_TEST_RUNTIME_ARGS="$runtime_args" "$test_root/toolchain/tls_platform_roots_test.sh" "$profile_compiler"
}

queue_profile bootstrap "$bootstrap" "$bootstrap_runtime_args"
queue_profile selfhost "$selfhost" "$selfhost_runtime_args $selfhost_profile_args"
while [ "$job_count" -gt 0 ]; do reap_job; done
[ "$job_failures" -eq 0 ] || exit 1

# These are the only two full-corpus jobs. Run both together and use the
# per-file worker setting to consume the remaining cores without nesting five
# additional worker pools.
wycheproof_workers=${MEH_SEC3_WYCHEPROOF_WORKERS:-$parallel_jobs}
case $wycheproof_workers in
	''|*[!0-9]*|0) echo "MEH_SEC3_WYCHEPROOF_WORKERS must be a positive integer" >&2; exit 2 ;;
esac
wycheproof_bootstrap_workers=$wycheproof_workers
wycheproof_selfhost_workers=$wycheproof_workers
queue_job bootstrap-wycheproof-full run bootstrap-wycheproof-full \
	env MEH_WYCHEPROOF_WORKERS="$wycheproof_bootstrap_workers" \
	MEH_WYCHEPROOF_COMPILER_ARGS="${MEH_WYCHEPROOF_BOOTSTRAP_ARGS:-$bootstrap_runtime_args}" \
	"$test_root/wycheproof/run.sh" "$bootstrap" full "$output/bootstrap-wycheproof"
queue_job selfhost-wycheproof-full run selfhost-wycheproof-full \
	env MEH_WYCHEPROOF_WORKERS="$wycheproof_selfhost_workers" \
	MEH_WYCHEPROOF_COMPILER_ARGS="${MEH_WYCHEPROOF_SELFHOST_ARGS:-$selfhost_runtime_args $selfhost_profile_args}" \
	"$test_root/wycheproof/run.sh" "$selfhost" full "$output/selfhost-wycheproof"
while [ "$job_count" -gt 0 ]; do reap_job; done
[ "$job_failures" -eq 0 ] || exit 1

printf 'completed: '; date -u '+%Y-%m-%dT%H:%M:%SZ' >>"$output/environment.txt"
echo "SEC-3 acceptance passed; evidence: $output"
