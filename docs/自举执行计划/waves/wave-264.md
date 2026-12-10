# Wave 264: Lossless Implicit Integer Widening W1 — Coercion Sites, `UnaryOperator.Widen`, and genz `@as`

- **Date**: 2026-12-10
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w264-stage1` (`10.83 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented **W1** of `docs/zx_integer_widening_plan.md` (§3.1, §3.2, §4.1–§4.3, §4.5, §6.2 W1) — single source of truth `core/type_table/widens`, `UnaryOperator.Widen` IR + canonical validation + coercion + constant folding + verification VM + hardware DAG extend + structured genz `@as(T, x)` emission, while preserving `integers.widen*` compatibility across all self-hosted packages until W3 `stage0` promotion.

## 1. Key Changes

1. **Core Widening Truth Source & `UnaryOperator.Widen`**:
    - Created `packages/core/src/type_table/widens.zx` encoding §3.1 lossless lattice (`u8 -> u16/u32/u64/i32/i64`, `u16 -> u32/u64/i32/i64`, `u32 -> u64/i64`, `i32 -> i64`) and registered `core/type_table/widens` in `packages/compiler/build/source_packages.zig`.
    - Added `Widen` to `packages/core/interfaces/memory/function_descriptors.d.zx`, `packages/core/src/expression_table/encode/unary_operator.zx`, `packages/core/src/expression_table/decode/unary_operator.zx`, `packages/core/src/expression_table/model.zig` (`rhs <= @backingInt(UnaryOperator.Widen)`), and `packages/core/src/ir.zig`.
    - Bumped `ir_version` (`39 -> 40`) in `packages/core/src/root.zig` and Zig fingerprint domain (`v101 -> v102`) in `packages/compiler/src/backends/zig/fingerprint/const.zx`.
2. **Compiler Coercion, IR Validation, Constants, Verification VM & Hardware Lowering**:
    - Extended `packages/compiler/src/zx/analysis/analyzer/expressions/coerce.zx` to emit `UnaryOperator.Widen` prior to `ValueKind.Some` wrappers (covering `T -> W?` and all §3.2 coercion positions).
    - Updated `packages/compiler/src/zx/ir/canonical/expressions/validation/payloads.zx` (`rhs < 4`) and `packages/compiler/src/zx/ir/canonical/expressions/rules/operators.zx` (validate `operand_index < context.index && widens(src, dst)`).
    - Extended constant folding (`packages/compiler/src/zx/analysis/constants/{next/operation,scalar/unary}.zx`), verification VM (`packages/compiler/src/verification/execution/{expression/unary,engine/ops/unary}.zx`), and hardware DAG lowering (`packages/compiler/src/backends/hardware/construction/lower/{expr,unary}.zx` via `UnaryKind.Extend`).
3. **Genz Structured `@as(T, x)` Lowering & Test Suite**:
    - Added `packages/genz/src/analysis/expressions/evaluate/widen_result.zx` emitting structured `ExpressionsBuiltinName.As` AST nodes and wired it into `packages/genz/src/analysis/expressions/evaluate/unary_result.zx`.
    - Added `packages/test/tests/ergonomics/integer_widening_test.zig` (`test-integer-widening` in `packages/test/build.zig`) testing the full widening lattice, indexing, list ops, spread overrides, loop updates, optionals, fallible `try!` returns, inlined helpers, `std:*` arguments, wider-LHS binary RHS, constant folding, and negative rejections (narrowing, signed/unsigned lossy casts, float conversions, array/optional element conversions).

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w264-stage1`)**: `wall=10.55s, max_rss=292MB, bin=10.83MB` (`infer 4708ms, emit 3869ms, write 279ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w264-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-integer-widening test-ergonomics test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0`.
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test test-stores` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Line & Rule Audits**:
    - `总非测试 Zig 净增行数`: `+5/-3 NET=+2` (`单文件最大 Zig 净增 = +1 <= 50`); `seed Zig 净变 = 0`; `unref = 0`.
    - `scripts/check_repo_rules.py` & `skills/codex-executor/scripts/audit_wave.py`: verified before commit (`REPO_RULES=PASS`, `AUDIT=PASS`).
