# Wave 362: `docs/behavior_health_diagnosis.md` Directive 1 — Self-Host `state_hooks.zig` AST Scan, Hooks Validation & Lowering into `.zx`/`.rx`

- **Date**: 2026-12-13
- **Reused Stage0 Generator**: `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap` (`12.19 MB` / `12,783,312 B`, SHA-256 `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`)
- **Diff Footprint**: `PROD_ZIG +204/-1667 NET=-1463` (`RATIO=0.1224`), `MAX_SINGLE=-1463` ([state_hooks.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig)), `SEED_NET=+0`, `EFF_RX_ZX=+3469` (`new_files=36`, `op_switch=+0`, `entries=+0`, `unref=0`).

## 1. Delivered Changes (`rx/analysis/state_hooks/` & Thin Host Wrapper)

1. **Pure `.zx`/`.rx` State Hooks Analysis & Lowering Modules ([packages/compiler/src/rx/analysis/state_hooks/](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/lower.rx))**:
    - Implemented [lower.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/lower.rx) orchestrating `@/zx/frontend/parser/program.rx` → [extract.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/extract.zx) → [walk.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/walk.zx) → [control_flow.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/control_flow.zx) → [emit.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/emit.zx) over canonical facade DTOs in [model.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/model.zx) (`source: string` + zero-copy `source_bytes: u8[]`).
    - Migrated all top-level hook extraction (`extract_constant`, `extract_destructure`, `extract_dispatch`, `extract_selector`, `extract_use_state`, `hook_destructure`), iterative worklist AST walking and Hooks/capability/single-slice write checks (`push_block`, `push_expr_children`, `walk_init`, `walk_shadows`, `walk_block_stmt`, `walk_branch`, `walk_evaluate`, `walk_setter_call`, `walk_generic_dispatch`, `walk_slice_action`, `walk_extra_action`, `walk_expr_node`, `walk_expr_ident`), iterative post-order DFS control-flow facts (`control_flow_node`, `control_flow_stmt`), and LIFO `.zx` lowering emission (`emit_prefix`, `emit_step`, `emit_cond_stmt`, `emit_write`, `emit_branch`, `next_uncond_setter`) plus shared helpers (`pattern_shadows`, `register_helper`, `ensure_used_slice`).
    - Every `.zx`/`.rx` file passes `zxc fmt --write` and `zxc lint --max-lines 240`.
2. **Facade Wiring & Thin Host Wrapper**:
    - Registered `RxLowerStateHooks` inside existing facade [facade.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/facade/facade.rx), [model.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/facade/model.zx), and [model_types.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/facade/model_types.zx) (`entries=+0`, `op_switch=+0`).
    - Shrunk [state_hooks.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig) from `1,779` lines to a `236`-line thin host that packs slice/reducer/import metadata, calls `RxLowerStateHooks.executeCanonical`, registers deduplicated selector/reducer helper programs onto `state.functions`, builds `store_bindings` (`$__state_{u_idx}`), parses `lowered_source`, and delegates to `Zx.analyze` / `Zx.link` / `Zx.releaseSyntax`.
    - `S0` checkbox in [docs/todos_self_hosted.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_self_hosted.md) intentionally remains `[ ]` until Wave 363 (`S0c-2`).

## 2. Verification & Metrics

- **`verify_tier1.py --stage0 w350-stage3 --partitions 4 --skip-tests`**: **`TIER1_VERIFY=PASS`** (`120.2s` idle total: `bootstrap-stage PASS`, `compiler test PASS`, `pkgs build PASS`, `cli build/test PASS`, `store_paths_test` `16/16`, `watch_test` `1/1`).
- **`smoke_stage1.py` (`w362-stage1`)**: **`wall=10.64s`**, **`max_rss=270MB`**, **`bin=12.47MB`** (`+0.04 MB`, `0.53 MB` headroom under `13.00 MB`, **`STAGE1_SMOKE=PASS`**; `main.json`: `9,519` modules, `4,575` generated, `infer 4968ms / emit 4753ms / write 299ms`).
- **Targeted Suites (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w350-stage3`)**: `packages/test` `test-state`, `packages/compiler` `test-rx`, and `packages/cli` `test-stores` all passed (`exit=0`).
- **Unreferenced, Lint, Unit Tests & Audits**: `report_unreferenced.py --fail-on-findings` (`manifests=7 files=0 exports=0 reachable=12120/12175`), `zxc lint --max-lines 240` on all `state_hooks/*.{zx,rx}` & `facade/{facade.rx,model.zx,model_types.zx}` (`exit=0`), 5-pkg ZX/RX `zxc lint --max-lines 2000` (`6PKG_LINT=PASS`, `packages/runtime/src` has zero `.zx`/`.rx`), `unittest` (`39/39 OK`), `REPO_RULES=PASS`, and `AUDIT=PASS POW=EXEMPT(diagnosis)` (`PROD_ZIG NET=-1463`, `op_switch=+0`, `entries=+0`).

## 3. Next Wave

- **Wave 363 (`S0c-2` Closeout)**:
    - Complete runtime E2E execution tests covering `*.state.zx` + `<Dispatch>` + `useState`/`useSelector`/`useDispatch` and add the `cli`/`watch`/`driver` equivalence fixture.
    - Run full `verify_tier1.py` **without `--skip-tests`** (including Batch A/B), measure `calc.zx` + cold `bin/zxc-bootstrap` end-to-end `zray -> bin` metrics into [perf_rss_100x_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/perf_rss_100x_diagnosis.md), and tick `S0 [x]` in [docs/todos_self_hosted.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_self_hosted.md) before entering `S1`.
