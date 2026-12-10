# Wave 262: Ergonomics Wave A1 — Zero-New-IR Core Language Features (E1, E2, E3 Compat, E4 Core, RX Sync)

- **Date**: 2026-12-10
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w262-stage1` (`10.83 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented zero-new-IR ergonomics core features (`docs/zx_ergonomics_and_builtin_properties_plan.md` Wave A1; E5 formatting deferred cleanly to Wave 263) across the pure ZX/RX frontend, analyzer, and RX type inference with **zero changes to `packages/core`, `packages/genz`, or production `.zig` files** (`PROD_ZIG NET=0`, `SEED_NET=0`, `0` ownership conflicts).

## 1. Key Changes

1. **Plan Reconciliation (`docs/zx_ergonomics_and_builtin_properties_plan.md`)**:
    - Reconciled the 7 overlapping entries with `docs/zx_integer_widening_plan.md` §7 (removing `.toU32`/`.toU64`/`.toI64` & `IntWiden*`, aligning Wave B Tier 2 promotion with widening W3, and delegating `integers.widen*` cleanup to `redundant-widen`).
2. **E3 Phase 1 (`pick`/`omit` Variadic + Legacy Compat)**:
    - Updated `packages/compiler/src/zx/analysis/analyzer/expressions/selection/keys.zx`, `packages/compiler/src/zx/frontend/syntax/program/order/selection.zx`, and `packages/compiler/src/rx/analysis/value_rules/selection.zx` so `obj.pick(...)` / `obj.omit(...)` accept 0 arguments, variadic string literals (`("a", "b")`), and legacy single string-literal array (`(["a", "b"])`) simultaneously while keeping self-hosted packages on `stage0`-compatible syntax.
3. **E1, E2, E4 Zero-New-IR Builtin Properties, Type Constants & `.last(n)`**:
    - Added modular builtin property lowering under `packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/{const,model,reject,literal_int,literal_float,in_range,type_constant,resolve_type_constant,tuple_at,tuple,optional,sequence_at,sequence_present,sequence,byte,sign,scalar,resolve}.zx` wired via `traversal/projection.zx` (`Action.Field`), preserving user-declared object fields (`Kind.Object` runs `field.zx` first):
        - **E1 (`2-tuple`)**: `.value` (`[0]`) and `.part` (`[1]`) restricted strictly to `length == 2` tuples (`Projection(tuple: true)`).
        - **E2 (`List` / `string` / `Tuple`)**: `.first`..`.sixth`, `.last`, and `.last(n)` (`calls/list/{const,plan,finish,finish_last}.zx`, `traversal/{model,calls/target,calls/map_target,lists/next}.zx`) lowering `List`/`string` to single-eval `Scope` (`utilities/bindings` + `finish`) + bounds-checked `Choice` returning `T?` / `u8?` and `Tuple` to `Projection(tuple: true)` with compile-time OOB diagnostics.
        - **E4 Core**: `T?` (`.isNull`/`.isNotNull` emitting `Binary(Equal/NotEqual, target, None)` for flow narrowing, `.orZero`, `.orEmpty`, `.orFalse`, `.orTrue`), numeric (`.isZero`, `.isNotZero`, `.isPositive`, signed `.isNegative`/`.isNonNegative`/`.isNonPositive`/`.sign`, integer `.isEven`/`.isOdd`, float `.isNaN`/`.isNotNaN`), `u8` (`.isAscii`, `.isDigit`, `.isHexDigit`, `.isAlpha`, `.isAlnum`, `.isUpper`, `.isLower`, `.isWhitespace`, `.toLower`, `.toUpper`), `bool` (`.not`), collections/strings (`.isEmpty`, `.isNotEmpty`, `.isSingle`, `.lastIndex`, `.tail`, `.init`), and `Tuple.length`.
    - Added `Enum.count` / `TaggedUnion.count` in `projections/member.zx` (unshadowed by enum members) and scalar type constants (`u8`..`i64` `.min`/`.max`/`.bitWidth`/`.byteSize`, `f32`/`f64`/`number` `.bitWidth`/`.byteSize`) in `projections/special.zx`.
4. **RX `<If>` Null Narrowing & Field Inference Sync**:
    - Extended `packages/compiler/src/rx/analysis/condition/walk.zx` so `.isNotNull` / `!.isNull` fields trigger `admit(...)` null narrowing in `<If>`.
    - Extended `packages/compiler/src/rx/analysis/inference/expr/leaf/field_leaf.zx` (`Mod.Enum.count` and scalar type constants) and `packages/compiler/src/rx/analysis/inference/{fields/{view,project_read,model,site_from_view,workflow,borrowed,builtin,builtin_seq,builtin_scalar,plan,read.rx},graph/{field_opt,field_app.rx},projections/candidate.zx}`.
5. **Tests**:
    - Added `packages/test/tests/ergonomics/builtin_properties_test.zig` and registered `test-ergonomics` in `packages/test/build.zig` covering E1, E2 (including single-evaluation `.callValue(` verification), E3 compat, E4 core + type constants, RX `<If>` narrowing + builtin inference, and negative compile/diagnostic guards.
    - Updated `packages/compiler/tests/language/types_test.zig:49` to preserve the tuple-vs-list negative check cleanly alongside the new `Tuple.length` property.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w262-stage1`)**: `wall=10.29s, max_rss=241MB, bin=10.83MB` (`infer 4656ms, emit 3826ms, write 258ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w262-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-ergonomics test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0` (`test-ergonomics` `5/5`, `test-rx-state-app` `8/8`, all other suites passing).
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test test-stores` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Line & Rule Audits**:
    - `总非测试 Zig 净增行数`: `+0/-0 NET=0` (`单文件最大 Zig 净增 = 0 <= 50`); `seed Zig 净变 = 0`; `unref = 0`.
    - `scripts/check_repo_rules.py` & `skills/codex-executor/scripts/audit_wave.py`: verified before commit (`REPO_RULES=PASS`, `AUDIT=PASS`).
