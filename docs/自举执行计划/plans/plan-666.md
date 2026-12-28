# Plan 666: `PW-1` — Container `<Provider>...</Provider>`, `capability="cap.method"` Single-Method Binding, Layered Onion Monomorphization, and Order-Preserving `TestTier` Digest

- **Goal**: Complete `PW-1` from [docs/zx_provider_wrapping_layers_plan.md](../../zx_provider_wrapping_layers_plan.md) and [docs/todos_self_hosted.md](../../todos_self_hosted.md), keeping all compiler and lint self-hosted `.rx`/`.zx` files compatible with pinned `stage0` (`w665-stage3`, no container `<Provider>` syntax inside self-hosted compiler/lint `.rx` files until `PW-3`).

## Shared Contract (`prepare.zig`)

- `pub const ProviderScope = enum(u8) { none, enter, exit };`
- `DispatchTarget.provider_scope: ProviderScope = .none`

## Concurrent Execution Tracks (`--owns` Strictly Disjoint)

### Track A — RX Schema, Steps, Container `<Provider>` AST Flattening, Synthetic `__scope`, Context Scope Exit & Zero-Cost Step Compaction

- **Owns**:
    - `packages/compiler/src/rx/schema/tree/validate/spec.zx`
    - `packages/compiler/src/rx/steps.zig`
    - `packages/compiler/src/rx/analysis/project/prepare/flow/tx_rewrite.zx`
    - `packages/compiler/src/rx/analysis/project/prepare/synthetic/{model.zx,open_node.zx,prepare_model.zx,provider.zx,finish.zx,prepare.rx}`
    - `packages/compiler/src/rx/analysis/project/prepare.zig`
    - `packages/compiler/src/rx/analysis/flow_compile.zig`
    - `packages/compiler/src/rx/analysis/project/flow.zig`
    - `packages/compiler/src/rx/analysis/program.zig`
    - `packages/compiler/src/rx/analysis/module_compile.zig`
- [x] Update `spec.zx` and `steps.zig` so `Provider` accepts `0..N` `Body` children
- [x] Extend `tx_rewrite.zx` and `prepare.zig:rewriteTx` to flatten container `<Provider>...</Provider>` into `__scope="enter"` + children + `__scope="exit"`
- [x] Thread `__scope` through `prepare/synthetic/` (`open_node.zx`, `prepare_model.zx`, `model.zx`, `prepare.rx`, `provider.zx`, `finish.zx`) and `prepare.zig` (`ProviderScope`, `PreviousCall` skip)
- [x] Implement `Flow.Step.skipped` compaction in `program.zig`, `module_compile.zig`, `flow_compile.zig` (`pushContextScope`/`popContextScope`), and `flow.zig` (`ProviderExit` zero-cost pop, `<Return>`-in-`<Provider>` safety via `scope_exit`, `$ctx` transparency)

### Track B — Single-Method `capability="cap.method"`, Layered Onion Monomorphization, Container Scope Tracking in Scanners, & `TestTier` Digest

- **Owns**:
    - `packages/compiler/src/rx/analysis/context/{cap_rewrite_model.zx,cap_effective_pairs.zx,cap_step_call.zx,plan_cap_rewrite.zx,validate_cap_provider.zx,extract_native_capabilities.zx,scan_native_step.rx,run_cap_rewrite.rx,root_rewrite_model.zx,plan_root_rewrite.zx,plan_root_call.zx,scan_flow_model.zx,scan_flow.zx,test_tier/model.zx,test_tier/digest.zx}`
    - `packages/compiler/src/rx/analysis/project/mixed/{ahead.zig,cap_rewrite.zig,root_rewrite.zig}`
    - `packages/compiler/src/zx/modules/test_tier.zig`
- [x] Track `call_provider_scopes` (`scope_saves` push/pop) across `scan_flow`, `plan_root_rewrite`/`plan_root_call`, and `cap_step_call`/`plan_cap_rewrite`, plus `ahead.zig` (`buildCapDecls`, `packRootInputs`, `prepareFlow`) and `root_rewrite.zig`
- [x] Collect known capability methods (`ahead.zig`, `extract_native_capabilities.zx`, `scan_native_step.rx`, `run_cap_rewrite.rx`) and `default_member` for single-function `.zx` `with` modules
- [x] Parse and validate `capability="cap.method"` in `validate_cap_provider.zx` (dot validation, unknown method error, signature check, default/named member lookup)
- [x] Implement per-`old_fn_id` override in `cap_effective_pairs.zx` and layered onion specialization in `cap_step_call.zx` via `planCapClones` against outer `st.active`
- [x] Preserve layer order and `scope_depth` in `cap_rewrite_model.zx`, `cap_rewrite.zig`, `test_tier/model.zx`, `test_tier/digest.zx` (`bt9-providers-v2\0`), and `zx/modules/test_tier.zig`

### Track C — RX Container `<Provider>` Formatter Audit & `PW-1` Integration/Runtime Tests

- **Owns**:
    - `packages/lint/src/rx/`
    - `packages/test/tests/formatting/rx/`
    - `packages/test/tests/state/{capability_provider_test.zig,context_provider_test.zig,multi_root_test.zig}`
- [x] Audit `packages/lint/src/rx/` for container `<Provider>` formatting & idempotency (confirmed clean without edits)
- [x] Add RX container `<Provider>` formatting test(s) under `packages/test/tests/formatting/rx/cases.ts`
- [x] Add comprehensive `PW-1` runtime & negative tests to `capability_provider_test.zig` (nested onion stacking, truncation override, duplicate wrapper nesting, outer whole-cap + inner single-method pass-through, `cap.method` default & named `with`, `<Return>` in `<Provider>`, cross-`.rx` module stacking & sealing, `useEffect` wrapping inheritance, negative diagnostics, and `TestTier` order/depth digest differentiation)
- [x] Add container `<Provider context=...>` and `<Provider state=...>` tests to `context_provider_test.zig` and `multi_root_test.zig`

## Serial Verification & Closeout (Main Execution Agent)

- [x] Clear `.zig-cache/bootstrap-functions` and `packages/compiler/.zig-cache/bootstrap-functions`, run `packages/compiler` and `packages/cli` tests via `scripts/run_bounded.py`
- [x] Run `packages/test` targeted suites (`test-state`, `test-rx-formatting`, `test-module-generation`, `test-bounds-proof`, `test-ownership-contracts`, `test-bt17`, `test-mut`, `test-standard-bt9-test-tier`) serially
- [x] Build root `ReleaseFast` binary (`./zig-out/bin/zxc`) and verify CLI format check on container `<Provider>`
- [x] Build monolithic `w666-stage1` (`-Dgenerated-partitions=0`), run `smoke_stage1.py`, `audit_wave.py --wave-gate --check-serve --unreferenced-bin`, `check_repo_rules.py`, and `unittest scripts/test_repo_rules.py`, then remove temporary `w666-stage1`
- [x] Check off `[x] PW-1` in `docs/todos_self_hosted.md`, write `wave-666.md`, update `HANDOFF.md`, clean commit & push
