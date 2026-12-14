# Wave 393: T-clean-3 消除 state_hooks 源码字符串改写器与全仓模板门禁

**结论**：完成 `T-clean-3` 与 `T-clean` 收口，以直接 `Program` AST 结构化降级彻底替换 `rx/analysis/state_hooks/` 全套 ZX 源码字符串模板与切片改写器，物理删除 35 个旧 `.zx` 文件并移除全部 `parseModule`/`probeTxnType`/`compileSynthetic`，在 `scripts/check_repo_rules.py` 启用全仓零源码模板硬门禁并同步并入 `.zx` 360 行默认 lint 上限调整；全量验证与门禁通过。

- **Smoke**: `bin=12.99 MB`（`13,620,416 B`，`Segment __TEXT=13,417,954 B`），`wall=9.31s`，`max_rss=280MB`
- **Verify**: `Tier 1 12/12 PASS (452.1s)`, `test-state PASS`, `runtime_e2e_test.ts 21/21`, 4 清单 `ownership=PASS (total=0)`, `unref 0f/0e (12475/12530)`, plain `zxc lint PASS (360L)`, `test_repo_rules 27/27 OK`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **直接 AST 降级流水线**：新增 `ast_lower/`（27 个 `.zx` 模块）直接在 `Program` 上完成上下文封装、状态快照、`useRef`/updater 与 `apply_main`/`apply_fn` 构造（[lower_ast.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/state_hooks/ast_lower/lower_ast.zx)），替代 `emit*.zx`、`apply_source*.zx`、`rewrite_*.zx` 等源码拼串器；并将 `body`/`apply_main`/`header`/`extract`/`walk`/`apply_plan`/`push_expr_children` 收敛为直调不拷贝循环以稳住代码生成体积。
- **零重解析宿主边界**：在 [module_result.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/frontend/module_result.zig) 新增 `programOutput` / `fromProgram` 并在 [state_hooks.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig) 直接以 `ModuleResult` 视图完成降级、`__zx_apply_fn` 链接与 `resolveTxnType` 探测，彻底清除 `frontend.parseModule`、`compileSynthetic`、`probeTxnType` 与 `// __ZX_APPLY_*__` 注释占位。
- **全仓零模板硬门禁与 360 行规范**：在 [check_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/check_repo_rules.py) 新增 `COMPILER_TEMPLATE_LITERAL_RE` 与 `RX_ANALYSIS_PARSE_MODULE_RE` 规则并补齐 [test_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/test_repo_rules.py) 单测；同步将 `.zx` 默认行上限由 240 调整为 360 行（[const.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/cli/src/cli/lint/const.zx) 与配套规范文档）。
- **Diff**: `packages/` 变更 `93 files changed, 7365 insertions(+), 5495 deletions(-)`；生产 `.zig` `+58 -62` 净 `-4L`，单文件最大 `+12L`（`module_result.zig`），`SEED_NET=+0`。
