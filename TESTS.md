# Test index and launch commands

Start with the smallest relevant check. This checkout contains extended crypto,
security, peer and release tests; compiler/runtime unit regressions remain in
`meh/tests`. Full audits and release gates are deliberately larger than individual
checks. LLVM consumers live in `llvm/`; provisioning and stub orchestration stay
in `scripts/`, `security/` and `toolchain/`.

## Roots and command conventions

Set absolute paths once. Every command below works from a foreign working
directory, including when checkout paths contain spaces:

```sh
export MEH_TEST_ROOT="/absolute/path/to/meh-tests"
export MEH_COMPILER_ROOT="/absolute/path/to/meh"
export MEH_BOOTSTRAP_ROOT="/absolute/path/to/meh-bootstrap"
T="$MEH_TEST_ROOT"
C="$MEH_COMPILER_ROOT"
B="$MEH_BOOTSTRAP_ROOT/mehc"
M="$C/mehc/mehc"
R="/absolute/path/to/new-reports"
```

`B` is an already built frozen bootstrap compiler; `M` is an already built full
self-hosted compiler, selected explicitly even when a runner has another default.
For BSD/stage-2 the default seed is instead
`$MEH_BOOTSTRAP_ROOT/build/standalone-v0/mehc`; pass `B` explicitly as shown.
The HTTP release and stage-2 gates build their own self-hosted compiler from `B`.
Match compiler binaries and native runtime libraries to the compiler checkout;
rebuild them in their own repositories when source changes. The AES API check
needs the full native compiler and static libraries.

Runners source `scripts/roots.sh`: `MEH_TEST_ROOT` overrides the test checkout;
`MEH_COMPILER_ROOT` overrides its sibling `../meh`; both are validated and
canonicalised. `MEH_BOOTSTRAP_ROOT` overrides the separate bootstrap checkout.
Invoke the script in the selected test checkout as well as setting the override.
From a compiler checkout, its launcher can dispatch, for example:

```sh
sh "$C/scripts/extended-tests.sh" wycheproof/run.sh "$M" smoke "$R/wycheproof"
```

Commands specify the declared interpreter, so non-executable evidence scripts
work too. POSIX runners need `sh`, review/policy/stub runners need Bash, and the
three legacy negative-handshake runners need Zsh. Standard shell utilities,
Git and the compiler's normal native build tools/libraries are assumed for
compiler checks. `timeout` below means GNU `timeout` or `gtimeout`. Use the
compiler's supported host (normally macOS/Linux; BSD gates run in prepared BSD
environments). Cross-compiling an object does not require a guest.

Each catalogue row gives its extra dependencies, network/VM class, skips and
output. **Temp** means binaries/cache/logs are in a fresh temporary directory,
removed at exit; console output remains. **Retain failure** means the runner
prints the retained diagnostic directory on failure and removes it on success.
**Reports** means an explicit report directory persists. `TMPDIR` can select a
temporary parent. Unless stated otherwise there is no skip condition and no
function selection. Missing dependencies fail; a runner returning 77 is not a
successful aggregate pass.

`MEH_TEST_RUNTIME_ARGS` is supported by parser fuzzing, certificate verification,
Go HTTP/2, OpenSSL/PQ interop, HTTP/2 TLS and client-auth runners, and SEC-3.
These flags are intentionally split on whitespace; use them for flags such as
`--runtime full`, not paths containing spaces. Other runners may hard-code the
runtime. Do not assume arbitrary flags after `COMPILER` are forwarded.

## What changed → which tests to run

| Change | Focused checks | Wider acceptance |
| --- | --- | --- |
| Crypto, AES or hardware dispatch | `toolchain/aes_api_test.sh`; Wycheproof smoke; standalone signing policy | Wycheproof full; SEC-3 across optimisation profiles; private-code evidence when secret-dependent code changes |
| Certificates, trust stores or validation | `toolchain/tls_root_recovery_test.sh`; `toolchain/tls_certificate_verification_test.sh` (includes public TLS); standalone credential/signature checks | SEC-3; macOS platform roots; stage-2 acceptance |
| TLS handshake, policy, authentication or tickets | Relevant `tls_*_test.sh` below; standalone early-data/ticket/post-handshake checks | OpenSSL/PQ interop; SEC-3; BSD smoke |
| HTTP/2, ALPN, framing or proxying | Go HTTP/2, HTTP/2 TLS, ALPN, CONNECT and proxy demo; compiler `http2pkg.meh` filtered functions | HTTP release; SEC-3; explicit public probes |
| Parser robustness | `security/parser_fuzz_test.sh` in `asan` and/or `plain` mode | SEC-3 runs bootstrap ASan and self-hosted plain profiles |
| LLVM IR, lowering, register allocation or native assembly | `llvm/bsd_object_emission_test.sh`; `llvm/ennui_qemu_test.sh` for Ennui; private-code review/revalidation as relevant | Human review of IR/native evidence; BSD smoke |
| Roots, launchers or platform orchestration | Six stub regressions plus `llvm/relocation_test.sh` and certificate supervisor Go test | Explicit QEMU/VPS operations only after bounded checks |

## Individual offline checks

| Purpose / canonical path and exact command | Compiler, dependencies and platform | Network/VM; skips; output |
| --- | --- | --- |
| Public/native AES vectors, hardware entry, wiping, bounds and unsupported CPU: `sh "$T/toolchain/aes_api_test.sh" "$M"` | Full native `M`; Ruby, Perl, static runtime/stdlib and crypto assembly | Offline; hardware availability is asserted on Darwin ARM64 (or `MEH_AES_REQUIRE_HARDWARE=1`); unsupported dispatch is always tested; Temp |
| Vendored crypto vectors: `sh "$T/wycheproof/run.sh" "$M" smoke "$R/wycheproof-smoke"` | `M` or `B`; jq, shasum; `MEH_WYCHEPROOF_COMPILER_ARGS` adds flags | Offline; exactly 108 documented SHA-1 skips; Reports |
| Full vendored crypto audit: `sh "$T/wycheproof/run.sh" "$M" full "$R/wycheproof-full"` | Same; 10,978 applicable cases; `MEH_WYCHEPROOF_WORKERS` defaults to 2 | Offline; same skips; Reports |
| Malformed/truncated DER, PEM, X.509, TLS, HTTP/2 and HPACK inputs: `sh "$T/security/parser_fuzz_test.sh" "$B" asan` | `B`, bootstrap C++ runtime and ASan toolchain | Offline; no skips; Temp |
| Same deterministic parser workload without ASan: `sh "$T/security/parser_fuzz_test.sh" "$M" plain` | `M`; mode defaults to `asan` when omitted | Offline; no skips; Temp |
| FreeBSD cross-architecture IR/object emission: `sh "$T/llvm/bsd_object_emission_test.sh" "$M"` | `M` with `emit-ir`, compiler `tests/toolchain/platformpkg.meh`; `$MEH_LLVM_PREFIX/bin/llc` if executable, otherwise PATH `llc` | Offline, no BSD host/VM required; both `freebsd/x86_64` and `freebsd/arm64` always run; Temp |

Wycheproof output must be absent or empty. Omitting its output argument uses a
Temp report directory that is deleted at exit. Selection is only `smoke` or
`full`, across all 58 pinned vector files; there is no runner option to select
one algorithm, file or tcID. `smoke.txt` is the fixed smoke selection, not a CLI
filter. [Wycheproof coverage](wycheproof/README.md) explains policy and provenance.
AES accepts `MEH_AES_TARGET`, but its resulting binary must run on the host;
this is not a cross-target execution harness.

## Loopback TLS and HTTP peers

These commands compile and start their own local peers and stop them on exit.
They use loopback sockets, ephemeral certificates and available local ports;
they need no public network or VM. Run checks with fixed ports sequentially
(the ALPN, AES-256, resumption, policy and legacy negatives use fixed ports).
OpenSSL means a version supporting the requested algorithms/options, including
`req -addext`; curl must support HTTP/2 where that protocol is asserted.
All take `M` explicitly below; bootstrap-compatible runners can also take `B`.
Runners setting `MEH_RUNTIME` need the bootstrap C++ runtime source available.

| Purpose / canonical path and exact command | Extra dependencies / requirements | Skips; output |
| --- | --- | --- |
| ECDSA certificate/signature handshakes in both directions: `sh "$T/toolchain/tls_ecdsa_client_test.sh" "$M"` | OpenSSL with P-256; bootstrap runtime | None; Temp |
| Ed25519 certificate/signature handshakes in both directions: `sh "$T/toolchain/tls_ed25519_client_test.sh" "$M"` | OpenSSL with Ed25519; bootstrap runtime | None; Temp |
| TLS 1.3 mutual authentication and post-handshake authentication: `sh "$T/toolchain/tls_client_auth_test.sh" "$M"` | OpenSSL; bootstrap runtime | None; Temp |
| Client-auth rejection and policy boundaries: `sh "$T/toolchain/tls_client_auth_negative_test.sh" "$M"` | OpenSSL; bootstrap runtime | None; Temp |
| AES-256-GCM/SHA-384 negotiation in both directions: `sh "$T/toolchain/tls_aes256_test.sh" "$M"` | OpenSSL; ripgrep; bootstrap runtime | None; Temp |
| ALPN selection, mismatch and client offer: `sh "$T/toolchain/tls_alpn_test.sh" "$M"` | OpenSSL, ripgrep; bootstrap runtime | None; Temp |
| Tickets, reuse, early-data acceptance/rejection/size limits and OpenSSL reuse: `sh "$T/toolchain/tls_resumption_test.sh" "$M"` | OpenSSL; bootstrap runtime | None; Temp |
| TLS 1.2 authentication policy, default/trickle deadlines, alerts, downgrade sentinels, malformed keyshare and no reconnect: `bash "$T/toolchain/tls_policy_test.sh" "$M"` | Go, OpenSSL, ripgrep, timeout; forces `--runtime full` | None; Temp (tails logs on failure) |
| Unsupported cipher must reject: `zsh "$T/toolchain/tls_unsupported_cipher_test.sh" "$M"` | Zsh, OpenSSL, ripgrep, bootstrap runtime | None; Temp |
| Truncated handshake must reject: `zsh "$T/toolchain/tls_truncated_handshake_test.sh" "$M"` | Zsh, OpenSSL, bootstrap runtime | None; Temp |
| Handshake timeout and shutdown: `zsh "$T/toolchain/tls_shutdown_timeout_test.sh" "$M"` | Zsh, OpenSSL, bootstrap runtime | None; Temp |
| RSA/P-256/P-384/P-521 intermediate-to-root recovery using DER/PEM anchors: `sh "$T/toolchain/tls_root_recovery_test.sh" "$M"` | OpenSSL, Perl (supervisor), timeout | None; Retain failure |
| Meh↔OpenSSL TLS 1.2/1.3 interoperability: `sh "$T/toolchain/sec3_openssl_interop_test.sh" "$M"` | OpenSSL, Perl, timeout | None; Retain failure |
| X25519MLKEM768 interoperability and classical fallback: `sh "$T/toolchain/tls_pq_interop_test.sh" "$M"` | OpenSSL with X25519MLKEM768; Perl, timeout; `MEH_OPENSSL` selects executable | Returns 77 if no capable auto-selected OpenSSL; explicit invalid/unsupported override returns 2; Retain failure after peer selection |
| Meh client→Go TLS/X.509 with h2 ALPN; Go HTTP/2 client→Meh server: `sh "$T/toolchain/sec3_go_http2_interop_test.sh" "$M"` | Go, timeout | None; helper retains failure diagnostics |
| curl HTTP/1.1 and HTTP/2 against Meh TLS: `sh "$T/toolchain/http2_tls_interop_test.sh" "$M"` | OpenSSL, curl with HTTP/2 | None; Temp |
| HTTPS through CONNECT, proving proxy was used: `sh "$T/toolchain/http_connect_proxy_test.sh" "$M"` | OpenSSL, Perl; compiler `tests/meh-test` | None; Temp |
| Coroutine HTTP/HTTPS and reverse proxy; reject untrusted then accept trusted certificate: `sh "$T/toolchain/tls_http_proxy_demo_test.sh" "$M"` | OpenSSL, curl | None; Temp |

The negative-handshake checks, policy check, and client-auth negative suite
assert different failure paths. Session-ticket encoding, resumption traffic,
post-handshake validation and live client authentication also remain distinct.
They are not interchangeable just because they reuse TLS fixtures.

## Checks that contact public hosts

These are explicit public-network operations even when invoked by an aggregate.
They compile locally and use no VM. Failures and skips differ by runner:

| Purpose / canonical path and exact command | Dependencies and platform | Skip policy; output |
| --- | --- | --- |
| Certificate validation with local TLS 1.2/1.3 trusted/untrusted/hostname/disconnect/stall cases, Meh server, then live TLS: `sh "$T/toolchain/tls_certificate_verification_test.sh" "$M"` | Go, timeout; supported macOS/Linux process groups | Live host defaults to `grimdork.net`, overridden by `MEH_TLS_TEST_HOST`; no network skip; Go helper retains failure diagnostics |
| macOS system CA bundle with EC/RSA chains: `sh "$T/toolchain/tls_platform_roots_test.sh" "$M"` | Darwin, readable `/etc/ssl/cert.pem`, timeout | Skips if host/bundle unavailable; contacts `example.com` and `grimdork.net`, network failures fail; Temp |
| Strict release HTTP/2 2xx probe: `sh "$T/toolchain/sec3_public_h2_probe_test.sh" "$M"` | ripgrep, timeout; fixed `grimdork.net` probe | No diagnostic endpoint override or network skip; Retain failure |
| Large HTTPS bodies and HTTP/2 flow control: `sh "$T/toolchain/tls_public_hosts_test.sh" "$M"` | curl, timeout; `github.com`, `www.google.com` | Skips if either curl reachability probe fails; Temp |
| HTTPS timing: `sh "$T/toolchain/tls_timing_test.sh" "$M"` | curl, timeout | Skips if curl cannot reach `MEH_TLS_TIMING_HOST` (default `grimdork.net`); Temp |

Timing's reachability host and workload URL are separate:
`MEH_TLS_TIMING_URL` defaults to
`https://grimdork.net/redact/syntax/manifest.json`; `MEH_TLS_TIMING_MS` defaults
to 3000. Override both host and URL together when testing another endpoint.
There is no global network-disable switch honoured by every runner.

## Standalone Meh checks and function filtering

These are separate checks without a dedicated shell runner. Use the full
self-hosted compiler's `test --run SUBSTRING` for functions; the filter is a
case-sensitive name substring, not a regex. A filter matching nothing reports
that fact and exits successfully, so verify the named function exists. `--count`
repeats functions; `--timeout` bounds the harness. Older bootstrap command
subsets may not provide this harness. Main-only programs run in full; they do
not offer function selection. Shell runners do not inherit this filter.

```sh
"$M" test --stdlib "$C/stdlib" --runtime full --run testTLSSigningPolicy "$T/toolchain/tls_signing_policy.meh"
"$M" test --stdlib "$C/stdlib" --runtime full --run testP256PrivateVector "$C/tests/toolchain/cryptopkg.meh"
"$M" test --stdlib "$C/stdlib" --runtime full --run testHTTP2Security "$C/tests/toolchain/http2pkg.meh"
"$M" test --stdlib "$C/stdlib" --runtime full --run testHuffmanBounds "$C/tests/toolchain/http2pkg.meh"
"$M" run --stdlib "$C/stdlib" --runtime full "$T/toolchain/tls_early_data.meh"
"$M" run --stdlib "$C/stdlib" --runtime full "$T/toolchain/tls_session_ticket.meh"
"$M" run --stdlib "$C/stdlib" --runtime full "$T/toolchain/tls_post_handshake.meh"
"$M" run --stdlib "$C/stdlib" --runtime full "$T/toolchain/tls_bad_signature.meh"
```

The first command rejects unaudited ML-DSA local TLS signing; the next three
select compiler-owned P-256, HTTP/2 security and Huffman bounds checks. The
four `run` commands check early-data configuration, ticket/PSK encoding and
replay, CertificateRequest/CertificateVerify validation, and malformed RSA
signatures respectively. These are offline, need no peers and have no skips;
output is on the console, with compiler-managed build/cache artefacts.

Additional standalone programs need deliberate inputs; these commands show
complete launch shapes (supply existing DER files and peers):

```sh
MEH_TLS_CERT_DER="/absolute/path/cert.der" MEH_TLS_KEY_DER="/absolute/path/key.der" \
  "$M" run --stdlib "$C/stdlib" "$T/toolchain/tls_credentials_reject.meh"
MEH_TLS_REJECT_HOST=127.0.0.1 MEH_TLS_REJECT_PORT=8080 \
  "$M" run --stdlib "$C/stdlib" "$T/toolchain/tls_reject.meh"
MEH_ALLOW_NETWORK_TESTS=1 \
  "$M" run --stdlib "$C/stdlib" "$T/toolchain/http_remote.meh"
"$M" run --stdlib "$C/stdlib" "$T/toolchain/bsd_bench.meh"
"$M" run --stdlib "$C/stdlib" "$T/toolchain/bsd_https_fetch.meh"
```

Credential rejection is offline and requires a matching valid certificate/key
as its positive control. TLS rejection needs a listening plain-HTTP peer; its
default is public `example.com:80`, so the shown override selects loopback.
Remote HTTP skips unless `MEH_ALLOW_NETWORK_TESTS=1`; default URLs are
`http://example.com/` and `https://example.com/`, overridden by `MEH_HTTP_URL`
and `MEH_HTTP_URL_TLS`. BSD benchmark is offline; BSD fetch contacts
`MEH_BSD_FETCH_URL` (default timing manifest URL above), uses
`MEH_BSD_FETCH_MS` (15000), and returns 2 for no network (BSD smoke translates
that into a skip). These use console output and compiler-managed artefacts.
`toolchain/sec3_h2_client.meh` is a separate controlled HTTP/2 request client,
currently not called by the Go interop runner. With an existing trusted loopback
HTTP/2 peer, run:

```sh
MEH_TLS_CA_DER="/absolute/path/ca.der" MEH_TLS_HOST=localhost MEH_TLS_SERVER_PORT=18443 \
  "$M" run --stdlib "$C/stdlib" "$T/toolchain/sec3_h2_client.meh"
```

It requires h2 ALPN and a direct 2xx response, has no skips, and writes console
output with compiler-managed artefacts. Other client/server fixtures below require their owning runners to supply
credentials, ports and expected results; they are not autonomous test gates.

## Aggregate gates and repeated coverage

| Gate / exact command | Requirements, scope and selection | Network/VM; skips and output |
| --- | --- | --- |
| SEC-3 acceptance: `sh "$T/security/sec3_acceptance.sh" "$B" "$M" "$R/sec3"` | Both compilers; Go, OpenSSL, PQ-capable OpenSSL, curl HTTP/2, Perl, jq, ripgrep, shasum, timeout; bootstrap ASan | Local peers plus public probes; platform roots may skip, PQ 77 fails this gate; absent/empty Reports |
| SEC-3 optimisation matrix: `sh "$T/security/sec3_matrix.sh" "$B" "$M" "$R/sec3-matrix"` | Runs acceptance for `0,1,2,3,s`; `MEH_SEC3_PROFILES=2,s` selects profiles | Same as acceptance for each profile; absent/empty Reports under `O0`…`Os` |
| HTTP release: `sh "$T/toolchain/http_release_test.sh" "$B"` | Bootstrap checkout/runtime and compiler build prerequisites; OpenSSL, curl HTTP/2, Perl | Local peers; public extras only with `MEH_ALLOW_NETWORK_TESTS=1`; Temp |
| BSD smoke: `MEH_STAGE1="$B" sh "$T/toolchain/bsd_smoke_test.sh" "$M"` | Built self-host and seed; LLVM llc, OpenSSL, curl for optional H2, bootstrap runtime; intended BSD release environment | Local peers plus default public fetch; `MEH_BSD_FETCH=0` disables fetch; fetch exit 2 skips; missing curl skips H2; Temp |
| Stage-2 runtime acceptance: `sh "$T/toolchain/stage2_runtime_acceptance_test.sh" "$B"` | Builds stage-2 with bootstrap runtime, then retained runtime matrix; OpenSSL, Perl, timeout for root recovery | Offline and loopback; no VM unless operator runs it inside one; no suite selection; Temp |

SEC-3 acceptance runs **both compiler profiles**, each containing:

- Compiler-owned `tests/security/compiler_regressions.sh`; parser fuzz (bootstrap
  `asan`, self-hosted `plain`); `cryptopkg.meh` functions `testP256PrivateVector`
  and `testCrypto`; compiler RSA signing runner; ML-DSA-44/87 and ML-DSA-65;
  ML-KEM-768 and ML-KEM-1024.
- Compiler `http2pkg.meh` functions `testHTTP2`, `testHTTP2Security` and
  `testHuffmanBounds` as separate jobs; compiler X.509 constraints runner.
- Certificate verification, Go HTTP/2, HTTP/2 TLS, OpenSSL interoperability,
  PQ interoperability, client-auth positive and negative, public H2 probe,
  and platform TLS roots runners from this checkout.
- Full Wycheproof for each compiler, after the earlier jobs complete.

`MEH_SEC3_JOBS` defaults to 5 and `MEH_SEC3_WYCHEPROOF_WORKERS` defaults to that
job count. `MEH_SEC3_BOOTSTRAP_ARGS` and `MEH_SEC3_SELFHOST_ARGS` add profile
flags to acceptance; the matrix sets them per optimisation level.
`MEH_WYCHEPROOF_BOOTSTRAP_ARGS` and `MEH_WYCHEPROOF_SELFHOST_ARGS` override
Wycheproof flags. There is no per-job/function selector in these shell gates.

HTTP release builds the self-hosted compiler (and a complete compiler when
needed), checks all `stdlib/http` and `stdlib/tls` modules with both seed and
self-host, and runs compiler `http_stream`, `http_router` and `http2pkg` fixtures.
It then runs compiler local HTTP framing/download helpers, extracted CONNECT,
HTTP/2 TLS and TLS proxy demo, and compiler PEM parsing. Its optional public
branch adds timing, public hosts and `http_remote.meh`.

BSD smoke runs compiler language `core` with seed and self-host (omit only with
`MEH_BSD_SKIP_LANG=1`), syscall metadata, ECDSA, Ed25519, client authentication,
HTTP/2 TLS when curl exists, **`llvm/bsd_object_emission_test.sh` for both
FreeBSD targets**, `bsd_bench.meh` and optional `bsd_https_fetch.meh`.

Stage-2 acceptance delegates to compiler `stage2_runtime_matrix_test.sh` with
`MEH_STAGE2_TLS_ACCEPTANCE=1`. That matrix builds stage-2 and regex ownership,
then state transitions, deadlock diagnostics, arena stress, stack migration,
morestack migration, coroutine secrecy, direct unbuffered select, native
parallelism, context ABI, zero/stack-entry checks, TLS root recovery from this
checkout, and select stress with buffers 0 and 256.

HTTP/2 TLS appears in SEC-3, HTTP release and BSD smoke; client authentication
appears in SEC-3 and BSD smoke; root recovery appears standalone and in stage-2.
SEC-3 repeats crypto/peer coverage with two compilers and five optimisation
profiles. Keep these overlaps: they exercise different compiler/runtime and
platform conditions. A focused pass does not replace an aggregate release gate.

## LLVM evidence tools and Ennui

Evidence generation requires **human semantic and machine-code review**;
success does not certify constant-time execution. These are offline and do not
start peers. `R` subdirectories for review/native generation must not exist.

| Purpose / canonical path and exact command | Requirements | Selection; output |
| --- | --- | --- |
| Private-code IR/assembly matrix: `bash "$T/llvm/private_code_review.sh" "$B" "$M" "$R/private-code"` | Both compilers, bootstrap source, Git, shasum, timeout; compiler `scripts/llvm-tool.sh` selects `opt`/`llc` | All 40 combinations: two compilers × Darwin/Linux ARM64/x86-64 × O0/O1/O2/O3/Os; Reports include commands, source/compiler hashes, IR, assembly, logs and register check |
| Native assembly evidence: `bash "$T/llvm/private_code_native_review.sh" "$R/native-code"` | Compiler LLVM selector for clang/llvm-objdump; timeout, shasum; runtime assembly sources | All 12 context/bridge_alias/syscall × four-target objects/disassemblies/hashes; Reports |
| Compare current raw IR with recorded matrix: `bash "$T/llvm/private_code_revalidate.sh" "$B" "$M" "$R/private-code"` | Same fixture and compiler profiles as original review, timeout; existing complete matrix | All 40 cases, no filter; console comparison results, Temp regeneration |
| Transitive private-code dependency inventory: `go run "$T/llvm/private_code_closure.go" "$R/private-code/selfhost-linux-arm64-O2/optimised.ll" > "$R/closure.tsv"` | Go, complete optimised review IR with all required roots | Single IR file; follows calls/constants and implicit stack-growth edges; TSV for human review |
| Darwin x86-64 reserved-register assertion: `awk -f "$T/llvm/check_stack_register.awk" "$R/private-code/selfhost-darwin-x86_64-O2/code.s"` | awk and generated assembly | One assembly file; console diagnostics, non-zero if r15 is written |
| Freestanding Ennui heap/service regression: `MEH_COMPILER="$M" sh "$T/llvm/ennui_qemu_test.sh"` | Full compiler with none/arm64 freestanding support; PATH `llc`, `llvm-readobj`, `qemu-system-aarch64`; compiler `ennui/ennui.meh` | **Real QEMU**, no network (`-nic none`), generic CPU default via `MEH_CPU`; no skips; checks relocations then guest PASS within polling bound; Temp |

The first three runners have no subset selector. IR revalidation does not
revalidate native machine code. The LLVM selector obeys the compiler's tool
configuration; BSD objects use their prefix/PATH rule and Ennui uses PATH tools
directly, so setting `MEH_LLVM_PREFIX` alone does not select Ennui tools.

## Bounded root/orchestration regressions

These checks use stub compilers, SSH/QEMU/image tools and fixture processes.
They require **no LLVM installation, bootstrap build, public network, VM or
VPS**. They use console output and Temp work, with no skips or suite filters.
Bash stub scripts require Bash, ripgrep, Git, tar and normal platform shell
utilities; POSIX root/profile checks need only shell utilities. The QEMU/image
stubs also use Perl/timeouts and simulate the Darwin/HVF checks.

```sh
sh "$T/scripts/roots_test.sh"
sh "$T/security/sec3_matrix_test.sh"
sh "$T/security/sec3_linux_vps_preflight_test.sh"
sh "$T/security/qemu_linux_sec3_preflight_test.sh"
bash "$T/toolchain/qemu_bsd_arm64_preflight_test.sh"
bash "$T/toolchain/build_freebsd_arm64_image_test.sh"
bash "$T/llvm/relocation_test.sh"
cache=$(mktemp -d "${TMPDIR:-/tmp}/meh-go-cache.XXXXXX")
GOCACHE="$cache" go test "$T/security/certificate_fixture.go" "$T/security/certificate_fixture_test.go"
rm -rf "$cache"
```

In order: root overrides/sibling discovery/missing roots; SEC-3 profile flags;
VPS prerequisites/staging/cleanup; Linux QEMU staging; BSD QEMU inputs/network
policy/staging; FreeBSD image provisioning/retry/failure; LLVM forwarding,
space-containing roots, tool selection/errors, BSD extraction and compatibility
links; certificate child exit/signal/timeout cleanup and reaping. The last test
requires Go and POSIX process groups (macOS/Linux), and does not run the live
certificate suite. It supports normal `go test -run TestCertificateChildFailures`.
A fresh temporary cache avoids stale Go cache artefacts.

The VPS/Linux-QEMU/BSD-QEMU regressions exercise production staging checks and
therefore require clean, committed compiler, test and bootstrap inputs. They
may refuse a dirty checkout before reaching their mocks. Provisioning assertions
inspect installation commands; that is why these tests stay outside `llvm/`.

## Real release operations (public network, guests and remote hosts)

These commands perform real provisioning or release validation. They are not
part of routine bounded checks. Use operator-controlled paths outside Git;
image state contains SSH private keys, pinned host keys and guest images.
QEMU operations require Darwin ARM64, QEMU **11.1.1** with HVF (no TCG fallback),
qemu-img/system-aarch64, matching EDK2 firmware, SSH tools, Git/tar and timeout
for preflights. Image builders additionally use `hdiutil`, `python3` and hashing
tools; the Linux builder needs curl. Existing Python usage here belongs to
these provisioning scripts. Builders need network access for guest packages.
Guests need CMake, Clang/LLVM, OpenSSL development libraries, zlib and compiler
build prerequisites; SEC-3 guests also need Go, curl HTTP/2 and PQ OpenSSL.

Supply all required values explicitly; these examples use absolute placeholders:

```sh
sh "$T/scripts/build-sec3-linux-arm64-image.sh" \
  --state "/absolute/path/new-linux-state" --memory 4096

sh "$T/scripts/qemu-linux-sec3-preflight.sh" \
  --image "/absolute/path/linux.qcow2" --seed "/absolute/path/linux-seed.iso" \
  --uefi-code "/absolute/path/edk2-aarch64-code.fd" --uefi-vars "/absolute/path/edk2-arm-vars.fd" \
  --ssh-user sec3 --ssh-key "/absolute/path/id_ed25519" --known-hosts "/absolute/path/known_hosts" \
  --host-key-alias sec3-qemu-arm64 --reports "$R/linux-qemu" --memory 4096 --timeout 5400

mkdir -m 700 "/absolute/path/new-freebsd-state"
bash "$T/scripts/build-freebsd-arm64-image.sh" \
  --state "/absolute/path/new-freebsd-state" --source-image "/absolute/path/freebsd-source.qcow2" \
  --uefi-code "/absolute/path/edk2-aarch64-code.fd" --memory 4096

MEH_BSD_FETCH=0 bash "$T/scripts/qemu-bsd-arm64-preflight.sh" \
  --reports "$R/freebsd-qemu" --freebsd-image "/absolute/path/freebsd.qcow2" \
  --freebsd-efi "/absolute/path/edk2-aarch64-code.fd" --freebsd-ssh-user meh \
  --freebsd-ssh-key "/absolute/path/id_ed25519" --freebsd-known-hosts "/absolute/path/known_hosts" \
  --freebsd-host-key-alias meh-freebsd-arm64 --memory 4096 --timeout 5400

sh "$T/scripts/sec3-linux-vps-preflight.sh" \
  --host vps.example.net --ssh-user meh --ssh-key "/absolute/path/id_ed25519" \
  --known-hosts "/absolute/path/known_hosts" --reports "$R/linux-vps" \
  --port 22 --timeout 5400 --profiles 0,1,2,3,s --wycheproof-workers 2
```

| Canonical operation | Prerequisites, network and selection | Outputs / failure policy |
| --- | --- | --- |
| `scripts/build-sec3-linux-arm64-image.sh` | Empty explicit state, mode 0700; downloads Ubuntu 26.04 ARM64 image plus checksum manifest, provisions LLVM 23.1 and PQ OpenSSL in real QEMU; `MEH_QEMU_FIRMWARE_DIR` selects firmware directory | State retains immutable prepared image, seed, keys, firmware inputs, readiness/hash metadata; failure retains state/log; no skips |
| `scripts/qemu-linux-sec3-preflight.sh` | Prepared immutable Linux image, NoCloud seed, firmware code/vars and pinned SSH trust; clean committed source checkouts; real HVF guest; full SEC-3 matrix with public probes | Absent/empty Reports: matrix, environment, guest logs; temporary overlay/firmware vars removed; no skips for missing prerequisites |
| `scripts/build-freebsd-arm64-image.sh` | Existing empty 0700 state; supplied verified FreeBSD ARM64 cloud image supporting NoCloud and firmware; guest network/pkg installs LLVM 23 and prerequisites | State retains prepared read-only image, seed, keys and source/prepared hashes; source image is preserved; no skips |
| `scripts/qemu-bsd-arm64-preflight.sh` | Complete FreeBSD input group, clean source checkouts, pinned SSH; real guest builds seed/self-host and runs BSD smoke; `MEH_BSD_FULL=1` adds stage-2 acceptance, syscall metadata, coroutine arena stress and compiler memory suite | Absent/empty Reports with restricted permissions, environment and run logs; temporary overlay removed. `MEH_BSD_FETCH=0` selects offline smoke/network restriction; default fetch enables outbound network |
| `scripts/sec3-linux-vps-preflight.sh` | Real provisioned Linux x86-64 VPS, LLVM 23.1 at `/usr/lib/llvm-23`, Go, curl, X25519MLKEM768 OpenSSL, build prerequisites, pinned SSH; clean checkouts; optional profile/worker selection as shown | Absent/empty Reports; stages source in remote temporary directory, builds and runs SEC-3 with public probes, retrieves reports and cleans remote work; no prerequisite skips |

Use paths and SSH identities accepted by each runner's validation; some guest
commands restrict embedded paths beyond shell quoting. Preflights archive
**committed HEAD**, including the separate test/bootstrap revisions, so commit
verified changes before attempting release evidence. SSH key/known-hosts
options for VPS must be supplied together, or both omitted to use SSH config.
`MEH_QEMU_IMG`, `MEH_QEMU_SYSTEM`, `MEH_SSH`, `MEH_SCP`, `MEH_TIMEOUT`,
`MEH_QEMU_READY_ATTEMPTS` override tools/readiness where supported;
`MEH_QEMU_SMP` controls BSD vCPUs and `MEH_QEMU_NETWORK_RESTRICTION` overrides
BSD's derived policy. Image scripts and preflights expose `--help` for their
complete option contracts. See compiler security/QEMU runbooks for release
prerequisites and interpretation; successful provisioning is not acceptance.

## Maintenance and helper entry points

| Purpose / exact command | Dependencies; network; output |
| --- | --- |
| Schema closure: `sh "$T/wycheproof/check-schema-closure.sh" "$T/wycheproof/corpus/testvectors_v1" "$T/wycheproof/corpus/schemas" "$T/wycheproof/vectors.txt" "$T/wycheproof/schemas.txt"` | jq, sort/cmp/diff; no compiler, offline; console, Temp scratch; no skips |
| Replace pinned corpus: `sh "$T/wycheproof/update.sh" FULL_40_HEX_UPSTREAM_COMMIT` | curl, tar, jq, shasum, Go with `GOEXPERIMENT=jsonv2`, upstream formatter/linter; public download; **writes corpus/provenance/checksums**; explicit maintenance, no skips |
| Emit AES test source: `ruby "$T/crypto/fixtures/aes/generate.rb" "$C" > "$R/aes-main.meh"` | Ruby, compiler crypto test source; offline; generated source (create parent first); use AES runner to supply instrumented stdlib |
| Direct certificate driver: `go run "$T/security/certificate_fixture.go" "$T" "$M"` | Go and compiler; same local plus **public TLS** suite as certificate runner; Retain failure |
| Direct Go HTTP/2 driver: `go run "$T/security/sec3_go_http2_fixture.go" "$T" "$M"` | Go and compiler; loopback only; Retain failure |
| TLS policy peer: `go run "$T/security/tls_policy_fixture.go" alert 19821` | Go, loopback; needs matching Meh client from policy runner; console; modes `idle`, `trickle`, `alert`, `version-alert`, `sentinel0`, `sentinel1`, `bad-keyshare`; idle/trickle dial an existing server, others listen; no skips |

`scripts/roots.sh` and `security/sec3_supervisor.sh` are sourced libraries, not
standalone checks. The supervisor owns bounded peer readiness/termination.
`wycheproof/runner.meh` is the audit execution helper: its low-level CLI is
`RUNNER VECTOR_FILE smoke [tcID ...]` or `RUNNER VECTOR_FILE full`, after building
with `"$M" build --stdlib "$C/stdlib" "$T/wycheproof/runner.meh" -o "$R/runner"`.
Prefer `wycheproof/run.sh`, which also validates checksums, selection and totals.
Direct helper execution is offline and emits results on stdout; it omits gate
validation and is not a replacement for smoke/full acceptance.

## Compatibility entry points

These aliases retain arguments, environment and exit status. Use the canonical
paths in new runbooks; the original script modes are preserved.

| Previous path / exact command | Canonical destination |
| --- | --- |
| `bash "$T/security/private_code_review.sh" "$B" "$M" "$R/private-code"` | `llvm/private_code_review.sh` |
| `bash "$T/security/private_code_native_review.sh" "$R/native-code"` | `llvm/private_code_native_review.sh` |
| `bash "$T/security/private_code_revalidate.sh" "$B" "$M" "$R/private-code"` | `llvm/private_code_revalidate.sh` |
| `MEH_COMPILER="$M" sh "$T/toolchain/ennui_qemu_test.sh"` | `llvm/ennui_qemu_test.sh` |
| `sh "$T/toolchain/aes_native_test.sh" "$M"` | `toolchain/aes_api_test.sh` (retained compatibility alias) |

`security/private_code`, `security/private_code_closure.go`,
`security/check_stack_register.awk` and `toolchain/fixtures/ennui_svc` are
relative symlinks to their canonical LLVM locations. Their dependencies,
network use, skips and outputs are exactly those of the canonical entries.

## Fixture ownership

Paths below are relative to this checkout unless prefixed `C/` (compiler root).
A shared fixture can have multiple runners; reuse is not duplicate test intent.

| Fixture(s) | Owning runner(s) |
| --- | --- |
| `crypto/fixtures/aes/{generate.rb,fixture.meh}` | AES API; AES native alias delegates |
| `wycheproof/runner.meh`, corpus, `vectors.txt`, `schemas.txt`, `smoke.txt` | Wycheproof smoke/full; schema helper; update maintenance |
| `security/parser_fuzz.meh` | Parser fuzz asan/plain; SEC-3 |
| `security/certificates/main.meh`, `security/certificate_fixture.go` | Certificate verification (Go driver generates credentials/peers) |
| `security/sec3_go_http2_fixture.go` | Go HTTP/2 interop |
| `security/tls_policy_fixture.go`, `toolchain/tls_policy_server.meh`, `toolchain/tls_bad_certificate.meh` | TLS policy |
| `toolchain/tls_client_fixture.meh` | ECDSA, Ed25519, AES-256, ALPN, PQ, OpenSSL interop, policy, root recovery, platform roots, Go HTTP/2 driver |
| `toolchain/tls_server_fixture.meh` | ECDSA, Ed25519, AES-256, ALPN, PQ, OpenSSL interop |
| `toolchain/tls_http_server_fixture.meh` | HTTP/2 TLS, CONNECT, unsupported cipher, truncated handshake, shutdown timeout, Go HTTP/2 driver |
| `toolchain/tls_client_auth_{client,server}.meh` | Client-auth positive/negative |
| `toolchain/tls_resumption_{client,server}.meh` | Resumption |
| `toolchain/http_connect_proxy.meh`, `C/tests/meh-test` | CONNECT (compiler helper also used by HTTP release) |
| `toolchain/tls_http_proxy_demo.meh` | TLS HTTP proxy demo |
| `toolchain/tls_public_hosts.meh`, `toolchain/tls_timing.meh` | Public hosts, timing respectively |
| `toolchain/sec3_h2_client.meh` | Standalone controlled-peer command above |
| `toolchain/sec3_public_h2_probe.meh` | Strict public H2 probe |
| `toolchain/bsd_bench.meh`, `toolchain/bsd_https_fetch.meh` | BSD smoke; standalone commands above |
| `toolchain/http_remote.meh` | Optional public HTTP release; standalone opt-in |
| `toolchain/tls_{early_data,session_ticket,post_handshake,bad_signature,credentials_reject,reject,signing_policy}.meh` | Standalone checks above; keep their distinct assertions |
| `llvm/private_code/main.meh` | LLVM private-code review and revalidation |
| `llvm/fixtures/ennui_svc/{entry.meh,boot.s,test.ld}`, `C/ennui/ennui.meh` | LLVM Ennui QEMU |
| `C/tests/toolchain/platformpkg.meh` | LLVM BSD object emission, called by BSD smoke |
| Compiler crypto/RSA/ML-DSA/ML-KEM/HTTP2/X509 fixtures and compiler regressions | SEC-3 membership listed above |
| Compiler HTTP/router/stream/PEM/download fixtures | HTTP release membership listed above |
| Compiler language/syscall/runtime/concurrency fixtures | BSD smoke and stage-2 membership listed above |

The obsolete, unreferenced `toolchain/tls_https.meh` expected the old
“not implemented” TLS stub and has been removed. `extraction-inventory.json`
remains the **historical extraction snapshot**, including original paths,
hashes and permissions; it is not a current-layout manifest.
