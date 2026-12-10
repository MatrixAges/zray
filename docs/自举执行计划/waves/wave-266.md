# Wave 266: Unified Builtin Unary Primitives (`docs/zx_ergonomics_and_builtin_properties_plan.md` Wave B)

- **Date**: 2026-12-10
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w266-stage1` (`10.84 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented **Wave B** of `docs/zx_ergonomics_and_builtin_properties_plan.md` (excluding `.toU64`/`.toI64` superseded by `docs/zx_integer_widening_plan.md`) — unified `UnaryOperator` IR (`4..31`), structured Zig builtin emission in `genz`, ZX & RX builtin property lowering and type inference, zero-copy borrow classification in `placement_observes.zx`, and fixed a pre-existing 3-allocation `types.construction_index` leak in `packages/compiler/src/rx/analysis/project/constraints.zig`, while preserving `stage0` compatibility across all self-hosted sources.

## 1. Key Changes

1. **Core IR & Expression Table (`packages/core`, `ir_version 40 -> 41`)**:
    - Extended `UnaryOperator` in `packages/core/interfaces/memory/function_descriptors.d.zx`, `expression_table/{encode,decode}/unary_operator.zx`, `src/ir.zig`, and `expression_table/model.zig` with 28 operators (`4..31`): `IntToF64`, `IntTryU8`, `IntTryU16`, `IntTryU32`, `Abs`, `IntClz`, `IntCtz`, `IntPopCount`, `IntByteSwap`, `IntIsPowerOfTwo`, `FloatIsFinite`, `FloatIsInfinite`, `FloatFloor`, `FloatCeil`, `FloatRound`, `FloatTrunc`, `FloatSqrt`, `FloatWiden`, `FloatNarrow`, `FloatBits`, `BoolToInt`, `StringBytes`, `StringTrim`, `StringTrimStart`, `StringTrimEnd`, `EnumOrdinal`, `TagName`, `ErrorName`.
2. **Backend Code Generation (`packages/genz`)**:
    - Added 10 Zig builtin tokens (`@abs`, `@clz`, `@ctz`, `@popCount`, `@byteSwap`, `@bitCast`, `@floor`, `@ceil`, `@round`, `@sqrt`) across `ast/rows/expressions.d.zx`, `node.zig`, `printer/model/token.zx`, `printer/text/token/names{.zx,/const.zx}`, and `printer/expression/builtin.zx`.
    - Added `packages/genz/src/analysis/expressions/evaluate/builtin_unary_result.zx` (pure structured AST via `ast/context/*` + `publishAstRows`) and wired `unary_result.zx`; updated `uniqueness/order/placement_observes.zx` so non-`Copy` builtin unaries observe `Use.Borrow` rather than forcing escapes.
3. **Compiler Frontend, Canonical Validation & RX Inference (`packages/compiler`, fingerprint `v102 -> v103`)**:
    - Updated `zx/ir/canonical/expressions/validation/payloads.zx`, added `rules/unary_builtin.zx` + wired `rules/operators.zx`, and added non-`Negate` guards in `constants/scalar/unary.zx`, `verification/execution/{expression/unary,engine/ops/unary}.zx`, and `backends/hardware/construction/lower/unary.zx`.
    - Implemented ZX builtin unary projections in `zx/analysis/analyzer/expressions/projections/builtin/` (`const.zx`, `unary_emit.zx`, `tagged.zx`, `scalar_builtin.zx`, `byte_name.zx`, `resolve.zx`, `scalar.zx`, `sequence.zx`): integer `.toF64`/`.tryU8`/`.tryU16`/`.tryU32`/`.abs`/`.leadingZeros`/`.trailingZeros`/`.popCount`/`.byteSwap`/`.isPowerOfTwo` (`IntPopCount(x) == 1` to avoid `std.math.isPowerOfTwo(0)` assertion), bool `.toU8`/`.toU64`, float `.isFinite`/`.isInfinite`/`.isInteger`/`.fract`/`.floor`/`.ceil`/`.round`/`.trunc`/`.sqrt`/`.toF64`/`.tryF32`/`.bits`, string `.bytes`/`.trimmed`/`.trimmedStart`/`.trimmedEnd`/`.isBlank`/`.isNotBlank`, enum `.ordinal`/`.name`, tagged union `.tagName`, and error set `.name`.
    - Extended RX field inference (`rx/analysis/inference/fields/{builtin,builtin_scalar,builtin_seq,model,workflow,read.rx}`, `graph/{field_list.zx,field_app.rx}`) with `WrapKnownList` (`u8[]` for `.bytes`) and scalar/metadata properties.
    - Fixed `types.construction_index.deinit(backing)` leak in `packages/compiler/src/rx/analysis/project/constraints.zig`.
4. **Tests (`packages/test/tests/ergonomics/builtin_properties_test.zig`)**:
    - Added 3 comprehensive suites covering integer/bool/float runtime & single-eval codegen, string `.bytes`/`.trimmed*`/`.isBlank*` & enum/union/error metadata & negative guards, and RX inference/codegen/runtime/negative guards.

## 2. Verified Metrics, Regressions & Audits

- **`smoke_stage1.py` (`w266-stage1`)**: `wall=9.80s, max_rss=282MB, bin=10.84MB` (`infer 4647ms, emit 3858ms, write 273ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w266-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-ergonomics test-integer-widening test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0` (`0` failures, `0` leaks).
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test test-stores` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Rule & Gate Audits**:
    - Verified via `scripts/check_repo_rules.py --files --base HEAD --check-serve` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve` (`AUDIT=PASS`).
