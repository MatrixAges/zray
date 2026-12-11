# Wave 284: Low-Hanging Cleanup Wave 1B — F2 Duplicate Audit, F3 Literal Narrow Cleanup & H5 Semantic Redundant-Boolean Lint

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 1B (`docs/zx_low_hanging_cleanup_plan.md` F2 + F3 + H5; `PROD_ZIG +1/-0 NET=+1`, `MAX_SINGLE=+1`, `SEED_NET=0`, `unref=0`)

## 1. Track F2 — Duplicate File Audit & Physical Deduplication

- **Physically merged & deleted (`git rm`, 2 duplicate files removed)**:
    - `packages/cli/src/cli/lint/source/same_format.zx` -> merged into [same_text.zx](../../../packages/cli/src/cli/lint/source/same_text.zx) (updated [formatted.rx](../../../packages/cli/src/cli/lint/source/formatted.rx)).
    - `packages/genz/src/analysis/consumer/literal.zx` -> merged into [literal_kind.zx](../../../packages/genz/src/analysis/expressions/evaluate/literal_kind.zx) (updated [enter.zx](../../../packages/genz/src/analysis/iteration/result/walk/enter.zx) and [independent.zx](../../../packages/genz/src/analysis/consumer/independent.zx)).
- **Documented deliberate preservations in [docs/zx_low_hanging_cleanup_plan.md](../../zx_low_hanging_cleanup_plan.md)**: Audited all remaining byte-identical groups across `packages/{cli,compiler,core,genz,lint,pkgs}/src` and confirmed each remaining pair binds distinct monomorphic `./model` / `../model` / `./execute_model` / `$store` types (`arena_runtime` vs `map_runtime`, `host/node/*/{busy,guard}`, `functions/requests/reference/publish` vs `invocation/regular/emission/publish`, `partition/{exports,stub}/import`, `iteration/{borrow,conversion}/walk/traverse`, `iteration/fields/{layout/apply_origin,projection/origin}`, `core/integer/{index,wide_index}/empty`, `record_staging`) or crosses independent package/responsibility boundaries.

## 2. Track F3 — Literal Integer Cast Cleanup (`26` Sites)

- Eliminated all **`26`** literal `integers.narrow(0)` / `integers.narrow(1)` calls across **`21`** `.zx` files in `packages/compiler/src` (`7` files) and `packages/genz/src` (`14` files) using typed literals (`0` / `1` in typed contexts or `const zero: u32 = 0` / `const one: u32 = 1` in untyped bindings), removing newly unused `import integers from "std:integer"` in `initialize_functions.zx`, `native_initialize.zx`, and `layers/depths.zx`.
- Verified `0` remaining literal `integers.narrow*(<digits>)` / `integers.widen*(<digits>)` calls across all 6 packages.
- Audited and intentionally preserved all **`3`** `integers.widen(integers.narrow(...))` sites (`uniqueness/memo/encoding/facts.zx:14,25`, `uniqueness/memo/encoding/growth/write.zx:21`) as deliberate `u32` binary wire-format overflow checks.

## 3. Track H5 — Semantic Redundant-Boolean Lint & Non-Optional `bool` Audit

- **Semantic lint implementation**:
    - Added `expr_extra: u32[]` to [packages/lint/src/semantic/shortcut/model.zx](../../../packages/lint/src/semantic/shortcut/model.zx) and [packages/lint/src/source.zig](../../../packages/lint/src/source.zig) (`+1` Zig line).
    - Implemented `inspectRedundantBoolBinary` and `inspectRedundantBoolConditional` (sharing `validSpan`) in [packages/lint/src/semantic/shortcut/collect.zx](../../../packages/lint/src/semantic/shortcut/collect.zx), reporting non-optional `bool ==/!= true/false` and `bool ? true/false : ...` strictly when the operand type equals `type_id_bool`, while preserving optional `bool?`.
    - Added H5 positive (`6/6` warnings on `bool`) and negative (`0/4` warnings on `bool?`) tests in [packages/test/tests/ergonomics/shortcut_lint_test.zig](../../../packages/test/tests/ergonomics/shortcut_lint_test.zig) (`test-shortcut-lint` `6/6` passed).
- **Full codebase H5 audit**: Audited all `35` `== true/false` / `!= true` expressions across `23` self-hosted `.zx` files and confirmed **100%** (`35/35`) operate on optional `bool?` (`executable?`, `recognized?`, `single?`, `collect?`, `unsupported?`, `last_nth?`, `index_of?`, `includes?`, `declared?`, `condition?`, `omit_tokens?`, `omit_comments?`, `naming?`, `style?`, `recognize?`, `Input = bool?`, `proven?`, `state_active?`, `reserved?`, `pure?`, `local?`, `forwarded?`, `buffered?`, `deep?`, `abi?`, `shallow?`, `flush_rows?`, `no_inline?`, `requirement?`), with `0` redundant non-optional `bool` comparisons or ternaries (`? true : false` = `0`) remaining.

## 4. Build, Smoke & Regression Verification

- **`w284-stage1` Build & Smoke (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `scripts/smoke_stage1.py`: **`wall=10.58s, max_rss=253MB, bin=11.25MB` (`STAGE1_SMOKE=PASS`)**.
    - `ZXC_CHECK_OWNERSHIP=1` (`w284-stage1`): **`[ownership-audit] total=0`** across `main`, `execution`, `io`, and `host`.
- **Regression Matrix & Formatting**:
    - `packages/test` (`test-shortcut-lint` `6/6`, `test-ownership-contracts`, `test-rx-inference`, `test-module-graphs`): **`exit 0`**.
    - `packages/compiler` (`test-rx`, `test` — all `387/387`): **`exit 0`**.
    - `packages/cli` (`build`, `test`, `test-stores`) & `packages/pkgs` (`zig build`): **`exit 0`**.
    - `zxc fmt --check` across all `26` modified `.zx`/`.rx` files: **`0` errors**.
- Ticked `[x]` on F2, F3, and H5 in [docs/todos_self_hosted.md](../../todos_self_hosted.md).
