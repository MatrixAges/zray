# Wave 292: `H3` Part 2 — Dedicated `error.InternalOverflow` Propagation (`rx`, `dsl`, `library`, `verification`, and CLI Listeners)

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 3 (`docs/zx_low_hanging_cleanup_plan.md` `H3` Part 2; `SEED_NET=0`, `unref=0`)

## 1. Overflow Error Propagation & Scope Cleared (`43` Mappings Across `25` Zig Files; `42` Repo-Wide Sites Remaining)

1. **`packages/compiler/src/rx/` (`23` H3 files / `40` mappings + explicit caller error sets)**:
    - Defined `pub const HostError = std.mem.Allocator.Error || error{InternalOverflow};` in [rx/root.zig](../../../packages/compiler/src/rx/root.zig) and propagated `InternalOverflow` through [rx/modules.zig](../../../packages/compiler/src/rx/modules.zig) (`2`), [rx/schema.zig](../../../packages/compiler/src/rx/schema.zig) (`1`), [rx/analysis/call.zig](../../../packages/compiler/src/rx/analysis/call.zig) (`1`), [rx/analysis/expression.zig](../../../packages/compiler/src/rx/analysis/expression.zig) (`4`), [rx/analysis/flow_compile.zig](../../../packages/compiler/src/rx/analysis/flow_compile.zig) (`1`), [rx/analysis/gateway.zig](../../../packages/compiler/src/rx/analysis/gateway.zig) (`1`), [rx/analysis/module.zig](../../../packages/compiler/src/rx/analysis/module.zig) (`1`), [rx/analysis/module_compile.zig](../../../packages/compiler/src/rx/analysis/module_compile.zig), [rx/analysis/program.zig](../../../packages/compiler/src/rx/analysis/program.zig) (`1`), [rx/analysis/project.zig](../../../packages/compiler/src/rx/analysis/project.zig), [project/constraints.zig](../../../packages/compiler/src/rx/analysis/project/constraints.zig) (`2`), [project/flow.zig](../../../packages/compiler/src/rx/analysis/project/flow.zig) (`2`), [project/history.zig](../../../packages/compiler/src/rx/analysis/project/history.zig) (`3`), [project/mixed.zig](../../../packages/compiler/src/rx/analysis/project/mixed.zig) (`2`), [project/mixed/ahead.zig](../../../packages/compiler/src/rx/analysis/project/mixed/ahead.zig) (`1`), [project/mixed/reuse.zig](../../../packages/compiler/src/rx/analysis/project/mixed/reuse.zig) (`3`), [project/mixed/state.zig](../../../packages/compiler/src/rx/analysis/project/mixed/state.zig) (`1`), [project/mixed/zx.zig](../../../packages/compiler/src/rx/analysis/project/mixed/zx.zig) (`2`), [project/prepare.zig](../../../packages/compiler/src/rx/analysis/project/prepare.zig) (`3`), [project/signatures.zig](../../../packages/compiler/src/rx/analysis/project/signatures.zig) (`1`), [project/source_graph.zig](../../../packages/compiler/src/rx/analysis/project/source_graph.zig) (`1`), [project/source_graph/collect.zig](../../../packages/compiler/src/rx/analysis/project/source_graph/collect.zig) (`1`), [rx/analysis/store.zig](../../../packages/compiler/src/rx/analysis/store.zig) (`3`), [rx/analysis/store/initializer.zig](../../../packages/compiler/src/rx/analysis/store/initializer.zig) (`2`), and [rx/analysis/store/registry.zig](../../../packages/compiler/src/rx/analysis/store/registry.zig).
    - Preserved [rx/syntax_adapter/root.zig](../../../packages/compiler/src/rx/syntax_adapter/root.zig) (`line 60`) for Wave 293 alongside `compiler/src/zx/**`.
2. **`packages/dsl/` & `packages/cli/` Error-Set Boundary**:
    - Widened [packages/dsl/src/diagnostic.zig](../../../packages/dsl/src/diagnostic.zig) (`pub const Error = error{ InvalidDsl, OutOfMemory, InternalOverflow };`) and [packages/dsl/src/root.zig](../../../packages/dsl/src/root.zig) (`validate` / `validateView`) so `dsl.refineAlloc` callbacks (`rx/root.zig`, `rx/steps.zig`) propagate `error.InternalOverflow` cleanly without remapping to `OutOfMemory`.
    - Widened explicit caller error sets in [packages/cli/src/cli/lint/source.zig](../../../packages/cli/src/cli/lint/source.zig) (`Error = rx.HostError`) and [packages/cli/src/cli/rx/collection.zig](../../../packages/cli/src/cli/rx/collection.zig) (`Error = rx.HostError || error{ReferenceDiagnostic}`).
3. **`packages/compiler/src/library/root.zig` (`2` mappings) & `packages/compiler/src/verification/root.zig` (`1` mapping)**:
    - Replaced both `IntegerOverflow`/`Overflow => OutOfMemory` arms in [library/root.zig](../../../packages/compiler/src/library/root.zig) (`applyEntry`, `Link.step`) and widened `Error`, `Result.compact`, `Result.buildEntries`, and `Envelope.CodecError`.
    - Replaced `Overflow`/`IntegerOverflow => OutOfMemory` in [verification/root.zig](../../../packages/compiler/src/verification/root.zig) (`generate`).
4. **Remaining Scope For Wave 293 (`42` sites across `30` files)**:
    - Verified via repo-wide Python/grep scan: `1` site in `packages/compiler/src/rx/syntax_adapter/root.zig:60` + `41` sites across `29` files in `packages/compiler/src/zx/**`.

## 2. Verification

- **`w292-stage1` Build & `smoke_stage1.py` (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=11.18s, max_rss=254MB, bin=11.30MB`** (`infer=4943ms, emit=4206ms, write=296ms`, **`STAGE1_SMOKE=PASS`**).
- **Regression Suites & Repo Gates**:
    - `packages/dsl` (`zig build`): **`exit 0`**.
    - `packages/compiler` (`test-rx`, `test`): **`exit 0`**.
    - `packages/cli` (`test`, `test-stores`, `zig build`): **`exit 0`**.
    - `packages/pkgs` (`zig build`): **`exit 0`**.
    - `packages/test` (`test-rx-inference`, `test-rx-state-app`, `test-rx-union-switch`, `test-rx-attribute-runtime`, `test-rx-text`, `test-module-graphs`, `test-verification` `74/74` enum + `31` Verification CLI + `8/8` public, `test-ownership-contracts`): **`exit 0`**.
    - `scripts/test_repo_rules.py`, `scripts/check_repo_rules.py`, and `skills/codex-executor/scripts/audit_wave.py`: see commit gate results.
