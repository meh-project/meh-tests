# Meh extended tests

Extended cryptographic audits, security acceptance matrices, parser fuzzing,
TLS peer and public-network interoperability checks, and QEMU/VPS release
validation for Meh. Focused compiler, sanitizer, coroutine, ABI, linker and
runtime regressions remain in the compiler repository.

Place `meh-tests` beside `meh`, or set `MEH_COMPILER_ROOT` to the compiler
checkout. `MEH_TEST_ROOT` overrides the test checkout. Runners resolve roots
independently of the working directory; quote paths containing spaces.
`MEH_BOOTSTRAP_ROOT` selects the separate frozen bootstrap checkout.

```sh
export MEH_COMPILER_ROOT=/path/to/meh
./wycheproof/run.sh /path/to/mehc smoke
./security/sec3_matrix.sh /path/to/bootstrap/mehc /path/to/selfhost NEW_REPORT_DIRECTORY
```

From the compiler checkout, `scripts/extended-tests.sh wycheproof/run.sh
/path/to/mehc smoke` defaults to `../meh-tests`. Ordinary compiler checks do
not require this checkout. Existing compiler arguments, runtime, timeout,
profile, worker and tool overrides remain available. Shared fixtures are
referenced under `$MEH_COMPILER_ROOT/tests`; extracted fixtures live here.

Full audits, public-network probes and VM/VPS matrices are explicit release
validation. Read each runner and the compiler's security and QEMU runbooks
before invoking them. Stub orchestration checks in `security/` and
`toolchain/qemu_bsd_arm64_preflight_test.sh` require no real hosts or guests.
Remote orchestration stages compiler, test and bootstrap sources separately
and records both compiler and test revisions.

## Provenance and contributions

`extraction-inventory.json` records every transferred path, its destination,
original SHA-256, permissions and symlink target at the compiler revision
recorded in that inventory. Corpus bytes, selection lists, checksum manifests,
licences and upstream provenance were preserved. Runner paths were then
adapted to the separate checkouts. This is a snapshot extraction; compiler
history is unchanged.

Keep changes small, preserve workloads and assertions, use British English,
and run shell syntax checks plus the affected bounded tests before committing.
Keep generated binaries, reports and VM images outside version control.
Project tooling uses the MIT licence; Wycheproof retains its upstream
Apache-2.0 licence and provenance in `wycheproof/corpus/`.

`toolchain/stage2_runtime_acceptance_test.sh` runs the retained stage-2 runtime
matrix with the extracted TLS root-recovery peer job enabled. The compiler's
stage-2 runner omits that acceptance job by default.
