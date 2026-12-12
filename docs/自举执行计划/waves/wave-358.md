# Wave 358: `docs/zx_state_hooks_plan.md` §15.3 S0b-2 — Loop-Free `StateBlock` Lowering & Pure `createState` Reducer Compilation

- **Date**: 2026-12-12
- **Reused Stage0 Generator**: `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap` (`12.19 MB` / `12,783,312 B`, SHA-256 `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`)
- **Diff Footprint**: `PROD_ZIG +70/-8 NET=+62`, `MAX_SINGLE=+54` (`packages/compiler/src/rx/analysis/app_state.zig`), `SEED_NET=+0`, `EFF_RX_ZX=+122` (`new_files=2`, `unref=0`, `op_switch=+0`, `entries=+0`).

## 1. Delivered Changes (`S0b-2` Pure Reducer Lowering)

1. **Loop-Free `StateBlock` Expression Parsing & Draft Scope Analysis**:
    - Added [parse_state_block.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend/parser/expressions/parse_state_block.zx) and [state_block_text.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend/parser/state_block_text.rx), wired via optional `state_block?: bool` on [expression_input/{parse_model.zx,parse.rx}](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend/expression_input/parse.rx) and `frontend.parseStateBlockInput` in [parse_expression.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend/parse_expression.zig) & [frontend.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend.zig) without altering `Storage.Request` or regular `.zx` parsing.
    - Added optional `draft_symbol?: u32` to [analyzer/local.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/local.zx) & [local/initial.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/local/initial.zx) and `draft_state: bool` to [expression_program/{input.zx,evaluate/request.zx}](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/expression_program/evaluate/request.zx) & [expression.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/expression.zig).
    - Extended [traversal/enter.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/traversal/enter.zx) and [scopes/enter.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/traversal/scopes/enter.zx) so a standalone Immer-style draft block lowers directly into a pure `ExpressionKind.Scope` IR expression with zero fake loops, zero new IR kinds, and zero `genz` backend changes.
2. **Full Compilation & Validation of `createState` Reducers**:
    - Extended `SliceReducer` in [app_state.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/app_state.zig) with `program: zx.ir.Program`, compiling every reducer and `extraReducer` body with `[state_param, (optional payload_param)]` bindings, `draft_state: true`, and `expected: slice_type`, running ownership analysis and `frontend.validateIr`, and reporting compile-time type/field/syntax diagnostics at exact `.state.zx` source locations.
3. **Tests (`packages/test/tests/state/app_state_test.zig`)**:
    - Extended [app_state_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/state/app_state_test.zig) verifying all `cart.state.zx` reducers (`added` with `.push` + destructuring + `+=`, `reset`, `extraReducers["session/reset"]`) and conditional `if (delta > 0)` reducers compile to pure (`stores.count() == 0`), loop-free (`kind != .Iteration`), IR-validated `zx.ir.Program`s and emit valid native Zig via `compiler.zig.emit`, plus compile-time diagnostics for reducer field type mismatches and unknown fields (`test-state 21/21`). (`S0` checkbox in [docs/todos_self_hosted.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_self_hosted.md) stays `[ ]` until `<Dispatch>` and ZX State hooks complete.)

## 2. Verification & Metrics

- **`verify_tier1.py --stage0 w350-stage3 --partitions 4 --skip-tests`**: **`TIER1_VERIFY=PASS`** (`236.6s`, `store_paths_test` `16/16`, `watch_test` `1/1`, `[ownership-audit] total=0`).
- **`smoke_stage1.py` (`w358-stage1`)**: **`wall=10.81s`** (`11.97s` on first post-link run), **`max_rss=265MB`**, **`bin=12.33MB`** (`+0.01 MB`, `0.67 MB` headroom under `13.00 MB`, **`STAGE1_SMOKE=PASS`**; `main.json`: `9,472` modules, `4,490` generated, `infer 5062ms / emit 4804ms / write 305ms`).
- **Curated Suites**: `compiler test-rx`, `cli test-stores`, and 9 `packages/test` suites (`test-state` `21/21`, `test-native-declarations`, `test-semantic-cache`, `test-persistent-cache` `5/5`, `test-cache-codec`, `test-rx-runtime`, `test-library-link`, `test-generators`, `test-shortcut-lint`) all passed (`0` fail).
- **Unreferenced & Lint & Audits**: `report_unreferenced.py --fail-on-findings` (`manifests=7 files=0 exports=0 reachable=12073/12128`), 6-pkg `zxc lint --max-lines 2000` (`LINT_EXIT=0`, `0` warnings on all touched files at `--max-lines 240`), `test_repo_rules.py` (`26/26 OK`), `REPO_RULES=PASS`, and `AUDIT=PASS` (`op_switch=+0`, `entries=+0`, `PROD_ZIG=+62`, `EFF_RX_ZX=+122`).

## 3. Next Wave

- **Wave 359 (`S0b-3`)**: RX `<Dispatch action payload />` lowering to a synthesized Store setter call + ZX State hooks (`useState`/`setState`/`useSelector`/`useDispatch`) + read/write set inference -> synthesized `setter` authorization & S0 completion tests.
