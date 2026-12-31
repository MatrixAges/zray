# Plan 667 — `PW-2`: ZX Second Readonly `Context` Parameter, RX `<Provider args={{ ... }}>` Constant Inline & Dynamic `$pctx` Slot Bubbling, Formatter/Lint, & Tests

> Reference: `docs/zx_provider_wrapping_layers_plan.md` (`PW-2`), `PW-1` committed in `d59346977`.
> Bootstrap window discipline: Self-hosted `.zx`/`.rx` sources inside `packages/{compiler,genz,lint,cli,core}` MUST NOT use `PW-1` container `<Provider>` or `PW-2` `(in: Input, ctx: Context)` / `<Provider args={...}>` syntax until `PW-3` promotes a new `stage0`.

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track A — ZX Second Readonly `Context` Parameter, Pattern Lowering, Store-Slot IR & Dead `$store` Removal

- `--owns`:
    - `packages/core/src/store_table/`
    - `packages/compiler/src/zx/frontend/`
    - `packages/compiler/src/zx/analysis/`
    - `packages/compiler/src/zx/ir/canonical/stores/`
    - `packages/compiler/src/zx/modules/source_signature/`
    - `packages/compiler/src/zx/modules/source_signature.zig`
- Checklist:
    - [x] Add `ProviderContext` variant to `packages/core/src/store_table/{model,slot_kind}.zx` (`$pctx.` prefix).
    - [x] Update `packages/compiler/src/zx/ir/canonical/stores/{declarations,call}.zx` for `$pctx.` & `$__zx_pctx` handles and `0x8000_0000` local-bound sentinel.
    - [x] Add `context_pattern.zx` and update `zx/frontend/parser/header/{model,initial,signature,generator_return}.zx` (remove `has_store` / `StoreOpen..StoreEnd`; add `context_name?: Span`, `context_pattern?: u64`).
    - [x] Remove `has_store` and propagate `context_name`/`context_pattern` through `zx/frontend/parser/{program.rx,program/local_span.zx,syntax/model.zx,syntax/native/{inspect,program}.zx,syntax/retention/program.zx}` and `parse.zig`/`module_result.zig`/`ast.zig`.
    - [x] Resolve & validate `export type Context = { ... }` in `zx/analysis/analyzer/signature*` (`Kind.Object`, no capability/`NativeReference`), publish `context_type?: u32` without altering `input_type`, remove dead `has_store` checks in `stores.rx`/`stores/authorize.zx`/`resolve_default.zx`, emit `$pctx.self` (`$__zx_pctx`) readonly store slot, lower `context_name` / `context_pattern` in `statements/traversal/initial.zx` (`context_param.zx`), and reject direct ZX-to-ZX calls to `Context`-bearing functions.
    - [x] Update `zx/modules/source_signature/{declarations.rx,initial.zx}` and `source_signature.zig` so `syntax.has_store` is removed cleanly while preserving downstream `has_store` ABI.

### Track B — RX `<Provider args={{ ... }}>`, Constant IR Inline, Dynamic `$pctx` Bridge & `genz` Adapter Support

- `--owns`:
    - `packages/compiler/src/rx/schema/`
    - `packages/compiler/src/rx/steps.zig`
    - `packages/compiler/src/rx/analysis/`
    - `packages/compiler/src/zx/modules/test_tier.zig`
    - `packages/genz/src/analysis/store/adapter/`
    - `packages/genz/src/analysis/store/begin/collect.zx`
    - `packages/genz/src/analysis/functions/body/execute/driver/prepare_step.zx`
    - `packages/genz/src/analysis/inline/apply.zx`
- Checklist:
    - [x] Add `args` attribute to `Provider` in `rx/schema/tree/validate/spec.zx`, `rx/steps.zig`, `rx/schema/attribute/role.zx`.
    - [x] Parse/validate `args` in `rx/analysis/project/prepare/synthetic/{open_node,model,prepare_model,provider,finish}.zx`, `prepare.rx`, `prepare.zig`, and reject direct RX `<Call>` to functions requiring `$pctx.self` in `rx/analysis/project/mixed/callees/post.zx` (+ check `state_hooks/ast_lower/`).
    - [x] Validate `Context` vs `args` matching, pre-compile compile-time constant `args` vs allocate dynamic `$pctx.<owner>_<call_idx>`, inline constant IR cleanly (preserving topological IR order), bubble dynamic `$pctx` slots across ZX helpers & sub-`.rx` modules, emit synthetic `__zx_pctx_bind` & `useEffect` pack bridges, wire `pctx_providers` in `ahead.zig`/`module_compile.zig`/`flow_compile.zig`/`flow.zig`, and include `args` in `TestTier` `provider_bindings_digest` (`bt9-providers-v3\0`).
    - [x] Support `0x8000_0000 | sym_id` local `$pctx` bindings in `packages/genz` (`prepare_step.zx`, `inline/apply.zx`, `store/begin/collect.zx`, `store/adapter/` with parentless zero-context support).

### Track C — Formatter/Lint Single-Source-of-Truth & Comprehensive `PW-2` Test Suite

- `--owns`:
    - `packages/lint/src/`
    - `packages/test/tests/`
- Checklist:
    - [x] Remove `header.has_store` in `packages/lint/src/policy/{const_file,micro_wrapper}.zx`, validate `context_name` & `context_pattern` bindings in `packages/lint/src/syntax/style/header.zx`, and verify/fix 90-column formatting of `(in: Input, { ... }: Context): Output` in `packages/lint/src/layout/`.
    - [x] Add ZX & RX formatting/idempotency test cases for `Context` headers and `<Provider args={...}>`.
    - [x] Add comprehensive `PW-2` runtime & negative diagnostic tests in `packages/test/tests/state/capability_provider_test.zig` (constant `Tag("api") + Tag("db")`, `Input = void`, destructuring, dynamic `$in`/`$ctx`/`$state` multi-hop ZX & cross-`.rx` sub-module, `useEffect`, whole-capability mixed `Context`, `TestTier` digest sensitivity, and all 9 negative diagnostics).

## Verification & Closeout Checklist (Main Agent Only)

- [x] Kill all 3 subagents upon completion; run `zxc format --write` / `zxc lint` on modified `.zx`/`.rx` files.
- [x] Run serial builds & tests via `scripts/run_bounded.py` (`ZXC_RESIDENT_GENERATOR=0`, `-j4`, `-Dzig-archive=...`): `packages/compiler`, `packages/cli`, `packages/test` (`test-state`, `test-rx-formatting`, `test-zx-import-order`, `test-standard-bt9-test-tier`, `test-module-generation`, `test-bounds-proof`, `test-ownership-contracts`, `test-bt17`, `test-mut`).
- [x] Build root `ReleaseFast` `./zig-out/bin/zxc` + build monolithic `w667-stage1` (`-Dgenerated-partitions=0`) and run isolated `scripts/smoke_stage1.py`; remove temporary `w667-stage1` afterward.
- [x] Pass `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin`, `check_repo_rules.py`, and `unittest scripts/test_repo_rules.py`.
- [x] Check `AGENTS.md` health diagnosis date, update `wave-667.md`, `HANDOFF.md`, `todos_self_hosted.md` (`[x] PW-2`), `plan-667.md`, commit & push cleanly.
