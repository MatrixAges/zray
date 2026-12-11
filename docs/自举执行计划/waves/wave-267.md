# Wave 267: RX Tagged Union `<Switch>`/`<Case>` Dispatch, Payload Narrowing, and Variant Constructors (`docs/zx_union_switch_literals_find_plan.md` Part C1)

- **Date**: 2026-12-10
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w267-stage1` (`10.86 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented **Part C1** of `docs/zx_union_switch_literals_find_plan.md` with **zero new IR `ExpressionKind` or `StatementKind`**, zero new RX tags/attributes (`Case value={T.Union.Variant}`), flow-sensitive `<subject>.<Variant>` payload narrowing across RX expressions & sub-cases, and RX 1-arg payload constructors `Alias.Union.Variant(expr)` while maintaining `stage0` compatibility across all self-hosted sources.

## 1. Key Changes

1. **RX Type Imports & Value Policy (`packages/compiler/src/rx/analysis/`)**:
    - `project/references/value_kind.zx`: admitted `kind_tagged_union` alongside `kind_enumeration` for RX `<Type>` value roots.
    - `value_rules/{selection,child}.zx`: admitted 1-argument uppercase-rooted union variant constructors (`Alias.Union.Variant(arg)` / `Union.Variant(arg)`) while enforcing RX value rules across payload arguments.
2. **RX Inference (`packages/compiler/src/rx/analysis/inference/` & `project/constraints/infer/`)**:
    - Unified `<subject_path>#<VariantName>` refinement entries in the existing `nonnull: string[]` stack (`project/constraints/infer/flow/{build_expr_req,push_case}.zx`, `expression_scope/mentioned.zx`).
    - Updated `expression/enum_member.zx`, `expr/{enum_check,model,active_variant,comp/union_field,leaf/push_union_ctor,leaf/field_leaf,leaf/leaf_prepare,eval_node_leaf,eval_comp}` for case-label variant resolution, narrowed `<subject>.<Variant>` payload field reads, and `Variant(payload)` constructors.
3. **ZX Refinement `Facts`, Projections, Canonical IR, & RX Flow Lowering (`packages/compiler/src/zx/` & `rx/analysis/`)**:
    - Extended `zx/ir/canonical/refinement/facts/{model,union_variant}.zx` and `zx/analysis/expression_program/{input,initial,facts/path}.zx` (plus `zx/analysis/expression.zig` `Options.union_tag_label`) so `<Case value={T.Union.Variant}>` lowers to `ExpressionKind.EnumValue` while pushing `<path>#<Variant>` refinements into RX lowering.
    - Updated `projections/{member,special,field}.zx` and canonical validation (`expressions/rules/{atoms,access}.zx`, `scopes/switch_valid.zx`) for `Kind.TaggedUnion`.
    - Updated `rx/analysis/{expression,flow_compile,project/flow}.zig` (`Scope.pathText`, `check_selection` variant count, `refineFlowCase` last-statement result extraction) and `project/flow/traversal/cases/diagnostic.zx`.
4. **`genz` Union Switch Codegen & Fingerprint Bump (`packages/genz` & `packages/compiler`)**:
    - `genz/src/analysis/selection/labels/eligible.zx`: immediately enabled direct Zig `switch` lowering for `Kind.TaggedUnion`.
    - `genz/src/analysis/literals/decode.zx`: read `field_names` for `TaggedUnion` `EnumValue` and omit `@as(union_type, ...)` casts on `TaggedUnion` switch prong labels (`cast = type_kind != Kind.TaggedUnion`).
    - `genz/src/analysis/statements/{traversal/execute/{case_plan,selection_finish},switch/{model,arm,selection}}.zx`: emitted `.Variant => { ... }` for every union case and a single trailing `else => { ... }` arm only when `cases.body_start.length < variant_count`.
    - `packages/compiler/src/backends/zig/fingerprint/const.zx`: bumped `v103 -> v104`.
5. **Tests (`packages/test/tests/rx/union_switch_test.zig` & `packages/test/build.zig`)**:
    - Added `test-rx-union-switch` covering exhaustive `<Switch>`, unit & payload variants, nested `<Switch>`, `$ctx.*`/`$in.req.*`/optional-narrowed subjects, 1-case + `<Default>`, object & `.pick(...)` payload constructors, generated Zig `zig test` execution, and 13 compile-time negative diagnostics.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w267-stage1`)**: `wall=10.72s, max_rss=293MB, bin=10.86MB` (`infer 4755ms, emit 3941ms, write 286ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w267-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-rx-union-switch test-rx-inference test-ergonomics test-integer-widening test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0` (`0` failures, `0` leaks).
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test test-stores` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Diff & Rule Audits**:
    - `总 Zig 净删行`: `+63` net production Zig lines (`+75 / -12`; test suite adds `union_switch_test.zig` + `build.zig` step).
    - `单文件最大 Zig 净增`: `+27` lines (`packages/compiler/src/rx/analysis/expression.zig`, `<= 50` cap).
    - `seed Zig 净变`: `0`.
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS`.
