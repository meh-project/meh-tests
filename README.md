# Meh extended tests

Extended cryptographic audits, security acceptance matrices, parser fuzzing,
TLS peer and public-network interoperability checks, and QEMU/VPS release
validation for Meh. Focused compiler, sanitizer, coroutine, ABI, linker and
runtime regressions remain in the compiler repository.

See [TESTS.md](TESTS.md) for test selection, exact launch commands, dependencies,
suite membership and offline, peer, public-network and VM distinctions.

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

## Extraction verification

The snapshot transferred 174 files. Transferred original test contents totalled 26,494,439 bytes (82.03%), plus
the platform scripts. After integration, tracked compiler test contents fell
from 32,300,191 to 5,806,151 bytes. Allocated compiler test-tree size fell from approximately 36 MiB to
11 MiB. Git history size is unaffected by a snapshot extraction.

Verification completed on macOS ARM64:

- Compared transfer bytes and permissions before deleting originals; checked
  unchanged fixtures and corpus bytes again after runner integration.
- Verified every Wycheproof checksum and the complete 21-schema closure.
- Rebuilt the compiler and passed all 58-file Wycheproof smoke reports:
  169 executed cases, 108 documented skips, zero failures, bounded to 240 seconds.
- Passed sibling-default, explicit space-containing root, foreign working
  directory, missing-checkout and Bash launcher checks.
- Passed SEC-3 profile orchestration with stub compilers and all four existing
  VPS/QEMU/image-builder regressions with stub tools. Inspected staged compiler,
  test and bootstrap archive members and explicit remote roots/revisions.
- Passed retained PEM parsing, native/LLVM keyshare selection and coroutine ABI
  checks with the external root deliberately missing.
- Passed certificate supervisor Go tests with a fresh `GOCACHE`; the pre-existing
  Go cache incorrectly reported standard packages as absent. Formatted changed
  Go sources with `gofmt`/`goimports` and checked shell syntax.

A temporary compiler outside its installed library layout initially could not
find shared runtime/stdlib libraries. Re-running with static libraries passed;
the test assertions and measurement settings were preserved. Full cryptographic
audits, live public-network probes and real VM/VPS matrices were not run.
