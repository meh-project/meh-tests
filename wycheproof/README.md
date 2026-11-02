# Wycheproof audit

This directory contains an offline, regression-oriented crypto audit based on
C2SP Wycheproof. The vendored files are unchanged upstream data; compatibility
selection belongs to the runner, never the corpus.

Run `./run.sh COMPILER smoke [OUTPUT_DIRECTORY]` for the release smoke gate or
replace `smoke` with `full` for all 10,978 applicable cases. Reports contain
file names, test-case identifiers and outcomes, but no keys, messages,
signatures, ciphertexts or shared secrets. A supplied output directory must be
absent or empty so reports from separate runs cannot be mixed.

`./update.sh FULL_UPSTREAM_COMMIT` is the only networked operation. It runs the
upstream formatter and schema lint before replacing the exact allowlist and
recalculating the SHA-256 manifest. Normal audit runs never use the network.

## Coverage and interpretation

The pinned [provenance](corpus/PROVENANCE), [vector allowlist](vectors.txt),
[schema closure](schemas.txt) and [hash manifest](corpus/SHA256SUMS) identify
the exact offline inputs. The runner checks the closure and requires every
smoke test-case identifier to occur exactly once.

Covered routes are AES-GCM, ChaCha20-Poly1305, HMAC SHA-224/256/384/512,
HKDF SHA-256/384, P-256 ECDSA SHA-256/512, Ed25519, X25519, supported SHA-2
RSA PKCS#1/PSS combinations, ML-KEM-768/1024 and ML-DSA-44/65/87.
SHA-1 groups in the two mixed RSA-PSS files are the only permitted skips;
`run.sh` checks their per-file and aggregate totals.

SHA-1, SHA-3, SHA-512/224, SHA-512/256, other AES modes, P1363 ECDSA,
HKDF SHA-224/512 and ML-KEM-512 remain outside scope. Valid cases must match
exactly; invalid inputs must reject; acceptable inputs may reject or match
exactly. Valid ML-KEM implicit-rejection cases must return the specified secret.
This is implementation/vector evidence, not a formal proof or certification.
The broader platform and peer requirements are in the
[security release gate](../../meh-docs/audits/security-remediation.md#sec-3-release-gate).
