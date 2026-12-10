# Wave 265: Lossless Implicit Integer Widening W2 — Symmetric Binary Peer Widening & Actionable Narrowing Diagnostics

- **Date**: 2026-12-10
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w265-stage1` (`10.81 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented **W2** of `docs/zx_integer_widening_plan.md` (§3.3, §3.5, §4.4, §6.2 W2) — symmetric lossless binary peer widening (`+ - * / %`, `== != < <= > >=`, `id32 < xs.length`, chained mixed-width arithmetic) via `UnaryOperator.Widen` while keeping untyped integer literals (`id32 + 1`, `1 + id32`, `id32 + (1 + 2)`, ternary/match literals) anchored to the typed operand, plus actionable integer narrowing & signed/unsigned mismatch diagnostics in `coerce.zx` and `operators/binary.zx`, and preserving `stage0` compatibility in all self-hosted packages.

## 1. Key Changes

1. **Actionable Integer Mismatch & Narrowing Diagnostics (§3.5)**:
    - Created `packages/compiler/src/zx/analysis/analyzer/expressions/integer_mismatch.zx` mapping `(actual, expected)` integer pairs (`2..7`) via `core/type_table/widens` to actionable hints (`integers.narrow(...)`, `integers.narrowShort(...)`, `integers.narrowByte(...)`, `integers.narrowSigned(...)`, explicit narrowing, or signed/unsigned conversion) while keeping diagnostic code `"type_mismatch"`.
    - Wired `integer_mismatch.zx` into both `packages/compiler/src/zx/analysis/analyzer/expressions/coerce.zx` (preserving `"expression type does not match its context"` for non-integer mismatches) and `packages/compiler/src/zx/analysis/analyzer/expressions/operators/binary.zx`.
2. **Phase 2 Symmetric Binary Peer Widening (§3.3, §4.4)**:
    - Created `packages/compiler/src/zx/analysis/analyzer/expressions/operators/untyped_number.zx` (iterative pure ZX predicate identifying pure untyped numeric literal expression trees across `Number`, unary `-`, `+ - * / %`, `?:`, and `match`).
    - Updated `packages/compiler/src/zx/analysis/analyzer/expressions/operators/right.zx` (`expected?: u32`) and `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/binary.zx` so non-logical binary ops with integer LHS pass `expected = null` when the RHS is not an `untypedNumber`, preventing premature coercion of wider/composite RHS expressions while keeping `id32 + 1` as `u32`.
    - Updated `packages/compiler/src/zx/analysis/analyzer/expressions/hints/binary.zx` (`left >= 2 && left <= 7 ? null : left`) so composite widened integer LHS chains (e.g. `in.b + in.s + in.u + in.wu`) are not spuriously wrapped in `Action.Coerce(u8)` from leftmost leaf probing.
    - Updated `packages/compiler/src/zx/analysis/analyzer/expressions/operators/binary.zx` to compute the lossless join via `core/type_table/widens`, insert `UnaryOperator.Widen` on the narrower operand (zero-copy after all validation checks so `stage0` ownership checks pass cleanly), and reject incompatible integer peers (`u32 + i32`, `u64 + i64`, `i32 < u64`) with actionable diagnostics.
3. **Tests & Pre-Widening Expectation Alignment**:
    - Extended `packages/test/tests/ergonomics/integer_widening_test.zig` with symmetric binary arithmetic/comparison matrices in both operand orders (`L < R` and `R < L`), `id32 < xs.length`, chained `u8 + u16 + u32 + u64`, complex RHS (`?:`, `match`, call, outer literal), constant folding, §3.4 post-widening, literal preservation regressions (`id32 + 1`, `1 + id32`, ternary/match literals), `@as` signed/zero-extension verification, and actionable narrowing/peer diagnostic assertions.
    - Updated the 3 obsolete pre-widening assertions (`u8 < u16`, `u32 < u64`, `i32 < i64` now valid `bool` comparisons per §3.3) in `packages/compiler/tests/language/operators/invalid_test.zig` and added 3 incompatible mixed-signedness rejection assertions (`u32 < i32`, `i32 < u64`, `i32 < u32`).

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w265-stage1`)**: `wall=10.43s, max_rss=292MB, bin=10.81MB` (`infer 4717ms, emit 3848ms, write 245ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w265-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-integer-widening test-ergonomics test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0`.
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test test-stores` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Line & Rule Audits**:
    - `总非测试 Zig 净增行数`: `+0/-0 NET=+0` (`单文件最大 Zig 净增 = +0 <= 50`); `seed Zig 净变 = 0`; `unref = 0`.
    - `scripts/check_repo_rules.py` & `skills/codex-executor/scripts/audit_wave.py`: verified before commit (`REPO_RULES=PASS`, `AUDIT=PASS`).
