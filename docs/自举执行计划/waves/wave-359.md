# Wave 359: `docs/zx_state_hooks_plan.md` §15.3 S0b-3a — RX `<Dispatch action payload />` Lowering onto Compiled State Reducers

- **Date**: 2026-12-12
- **Reused Stage0 Generator**: `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap` (`12.19 MB` / `12,783,312 B`, SHA-256 `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`)
- **Diff Footprint**: `PROD_ZIG +222/-1 NET=+221`, `MAX_SINGLE=+133` ([prepare.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/prepare.zig)), `SEED_NET=+0`, `EFF_RX_ZX=+21` (`new_files=0`, `unref=0`, `op_switch=+0`, `entries=+0`).

## 1. Delivered Changes (`S0b-3a` RX `<Dispatch>`)

1. **RX Schema, Steps & Graph Integration**:
    - Added `Dispatch` (`Tag.Dispatch`, `flow.Dispatch` with `action` + optional `payload`) across [steps.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/steps.zig), [rx/schema/attribute/role.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/schema/attribute/role.zx) (`payload` -> `Role.Value`), [rx/schema/execution/{admit,const,model,tag}.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/schema/execution/tag.zx), [rx/schema/tree/validate.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/schema/tree/validate.zx), [rx/dependency_graph/flow/project.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/dependency_graph/flow/project.zx), and [prepare/flow/raw/capacity.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/prepare/flow/raw/capacity.zx).
2. **`Dispatch` Resolution, Validation & Store Setter Lowering**:
    - Exposed `Definition.slices` in [store.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/store.zig) & [store/registry.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/store/registry.zig), and added `prepareDispatch` (`CalleeKind.Dispatch` / `DispatchTarget`) in [prepare.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/prepare.zig) to validate `<State>` scope authorization, resolve slice reducer definitions (`<alias>.<reducer>` and `<alias>.<slice>.<reducer>`), enforce payload presence/absence and type checking, and synthesize the `[$state..., payload?]` input argument.
    - Added `CompileDispatch` in [callees/{bind,lookup,model}.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/mixed/callees/bind.zx) and `compileDispatch` in [mixed/zx.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/mixed/zx.zig) to emit a `.transaction` `StoreSet` wrapper function preserving reducer `.constant` bindings, wrapping `.borrowed` reducer results in `.unary(.copy)` for `stores_owned`, and populating matching `StoreTable.handles`.
3. **Tests (`packages/test/tests/state/rx_state_test.zig`)**:
    - Extended [rx_state_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/state/rx_state_test.zig) with positive `<Dispatch>` tests (payload expression, static string payload, zero-arg reducer, and multi-slice named exports validated via `compiler.validateIr` + `compiler.zig.emit`) and 6 negative diagnostics (undeclared state, unknown reducer, missing payload, unexpected payload, payload `type_mismatch`, and `Parallel` ban), bringing `test-state` to **24/24**. (`S0` checkbox in [docs/todos_self_hosted.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_self_hosted.md) stays `[ ]` until ZX State hooks complete.)

## 2. Verification & Metrics

- **`verify_tier1.py --stage0 w350-stage3 --partitions 4 --skip-tests`**: **`TIER1_VERIFY=PASS`** (`224.2s`, `store_paths_test` `16/16`, `watch_test` `1/1`, `[ownership-audit] total=0`).
- **`smoke_stage1.py` (`w359-stage1`)**: **`wall=11.71s`**, **`max_rss=266MB`**, **`bin=12.35MB`** (`+0.02 MB`, `0.65 MB` headroom under `13.00 MB`, **`STAGE1_SMOKE=PASS`**; `main.json`: `9,472` modules, `4,490` generated, `infer 4994ms / emit 4721ms / write 286ms`).
- **Curated Suites**: `compiler test-rx`, `cli test-stores` (`8` suites), and 9 `packages/test` suites (`test-state` `24/24`, `test-native-declarations`, `test-semantic-cache`, `test-persistent-cache` `5/5`, `test-cache-codec`, `test-rx-runtime`, `test-library-link`, `test-generators`, `test-shortcut-lint`) all passed (`0` fail).
- **Unreferenced & Lint & Audits**: `report_unreferenced.py --fail-on-findings` (`manifests=7 files=0 exports=0 reachable=12073/12128`), 6-pkg `zxc lint --max-lines 2000` (`LINT_EXIT=0`, `TOUCHED_LINT=0` at `--max-lines 240`), `test_repo_rules.py`, `REPO_RULES=PASS`, and `AUDIT=PASS` (`op_switch=+0`, `entries=+0`).

## 3. Next Wave

- **Wave 360 (`S0b-3b`)**: ZX State hooks (`useState` / `setState` / `useSelector` / `useDispatch`) + read/write set inference -> synthesized `setter` authorization + S0 multi-slice error + `watch/driver` equivalence fixture, then tick `S0 [x]`.
