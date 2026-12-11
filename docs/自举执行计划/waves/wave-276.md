# Wave 276 — `genz` `UnaryOperator.StringBytes` Growth-Wrapped Lowering Fix

- **Stage0 Used**: `w274-stage1` -> `w276-stage1` (`11.22 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `HEAD=87e16327b`)
- **Work Breakdown**:
    1. **`genz` `UnaryOperator.StringBytes` Lowering (`packages/genz`)**:
        - [run.rx](../../../packages/genz/src/analysis/tasks/parallel/execute/run.rx): forwarded `state_active: $in.store.active, represented: $in.projection.selected` to `<Call fn="../../../expressions/evaluate/operator" ... />`.
        - [operator.zx](../../../packages/genz/src/analysis/expressions/evaluate/operator.zx): imported `selectListType`, added `state_active` / `represented` to `Input` and `frame` / `type_id` / `wrap_bytes` to `Unary`, computing `wrap_bytes = operator == UnaryOperator.StringBytes && selectListType(...)`.
        - [unary_result.zx](../../../packages/genz/src/analysis/expressions/evaluate/unary_result.zx): imported `emitBorrowed` and wrapped `UnaryOperator.StringBytes && in.wrap_bytes` with `emitBorrowed({ lower: in.frame, writer: in.writer, type_id: in.type_id, value: in.value })` so `.bytes` / `b"..."` / `string -> u8[]` coercions produce borrowed `zx.Slice(u8)` (`.cap = 0`) whenever the target `u8[]` is growth-wrapped.
    2. **End-to-End & Codegen Regression Coverage (`packages/test`)**:
        - [builtin_properties_test.zig](../../../packages/test/tests/ergonomics/builtin_properties_test.zig): added `"Wave 276: StringBytes wraps literal, byte-string, string .bytes and coercion as borrowed zx.Slice(u8) when growth-wrapped"` covering growth-wrapped `u8[]` loop, `copy("hello".bytes).push(33).value`, `copy(b"world").push(33).value`, `copy(in.s.bytes).push(63).value`, read-only `.bytes`/`b"..."` consumers, `"abc"`/`in.s` coercions, `fromSlice` codegen checks, native `zig test` execution via `runGeneratedRunner`, and `compileZxModules` `std:bytes` multi-module validation.
        - Verified `PROD_ZIG +0/-0 NET=0` (`zxc fmt --check` + `zxc lint` -> `W276_GENZ_LINT_OK=1`).
    3. **Follow-up Guard Note**:
        - Switching existing `bytes.fromText("...")` calls to `"..." .bytes` in self-hosted packages during Ergonomics Wave D1 must wait until the next Tier 2 `stage0` promotion bakes in Wave 276's `StringBytes` lowering fix.
- **Verification**:
    - `scripts/smoke_stage1.py --bin .zig-cache/verification-tmp/w276-stage1/bin/zxc-bootstrap`: **`wall=11.21s, max_rss=298MB, bin=11.22MB`** (`infer 4995ms, emit 4232ms, write 286ms`, `STAGE1_SMOKE=PASS`).
    - `packages/test`: **`13/13` suites** (`test-ergonomics test-literals-patterns` + 11 remaining suites, `0` leaks).
    - `packages/compiler` (`zig build test-rx test`), `packages/cli` (`zig build` + `zig build test test-stores`), `packages/pkgs` (`zig build`): all passed (`exit 0`).
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS`.
- **Self-Hosted Delta Summary**:
    - `总 Zig 净删行`: `0` (`PROD_ZIG +0/-0 NET=0`)
    - `单文件最大 Zig 净增`: `0`
    - `seed Zig 净变`: `0`
