# Wave 342: `zx_pipeline_lint_plan.md` P0 — End-to-End `test-pipeline` Regression & Codegen Equivalence Suite (`9/9` Pass)

- **Date**: 2026-12-12
- **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w336-stage3/bin/zxc-bootstrap` (`11.82 MB` / `12,389,328 B`, SHA-256 `bb262ff4e63806b462cb8ccd8f56935a9b344db3f3811d529e4dacd544e00912`)
- **Wave Type**: Pipeline Regression Protection Test Suite (`PROD_ZIG +0/-0 NET=0`)

## 1. Test Coverage Implemented (`packages/test/build.zig` + `packages/test/tests/language/pipeline_test.zig`)

Registered `test-pipeline` in `packages/test/build.zig` with 9 end-to-end tests:

1. **Runtime arithmetic & private helpers**: verifies multi-stage arithmetic, helper argument placement, and conditional clamping via `runGeneratedRunner`.
2. **Evaluate-once semantics**: verifies repeated `_` usage (`_ * _ + _`) executes the producer stage loop strictly once in emitted Zig (`while`/`for` count = `1`) and returns exact results (`91`).
3. **Error propagation & `try` recovery**: verifies direct `error.IndexOutOfBounds` propagation and `try` fallback recovery around a pipelined helper.
4. **Tuple `Input` packing across imported modules**: verifies `_` in non-first and multi-element tuple positions (`double(_) -> add(in.delta, _) -> clamp(_, in.lo, in.hi)`).
5. **Placeholder scoping**: verifies `.map(v => v + _)` collection capture at runtime (`46`) and negative compile errors for out-of-scope `_`, omitted `_` (`a pipeline stage must reference its input with _`), and async boundary crossing (`pipeline placeholders cannot cross callback boundaries` on `await async (_ + 1)`).
6. **`compiler.format` idempotency**: verifies formatting raw compact >30-column pipelines is byte-identical on re-format and compiles cleanly.
7. **Pipeline lint rules**: verifies >30-column single-line pipelines pass after `wide_pipeline` removal, while 2-step pipelines trigger `short_pipeline` and multi-line stages trigger `multiline_pipeline`.
8. **Ownership audit & zero-copy threading**: threads owned `u64[]` across 4 `.push(...).value` stages with `analyzeOwnershipConflicts == 0` and runtime slice verification.
9. **Generated Zig operation equivalence**: compares token-normalized core Zig compute operations between a 3-stage pipeline and an equivalent named `const` chain.

## 2. Verification & Gate Audits

| Check                     | Command / Scope                                                                                                                                                                                  | Observed Result                                                       |
| :------------------------ | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------- |
| `packages/test` Pipelines | `cd packages/test && zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w336-stage3 test-pipeline test-shortcut-lint test-walk test-private-functions test-ownership-contracts` | **`5/5` test steps passed (`9/9` pipeline tests, exit `0`, 0 leaks)** |
| Repo Rules Tests          | `PYTHONPATH="$PWD/scripts" python3 -m unittest scripts/test_repo_rules.py`                                                                                                                       | **`26/26 OK`**                                                        |
| Repo Rules & Wave Audit   | `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --base HEAD --diagnosis-gate --check-serve`                                                                             | **`REPO_RULES=PASS` · `AUDIT=PASS`** (`PROD_ZIG +0/-0 NET=0`)         |
