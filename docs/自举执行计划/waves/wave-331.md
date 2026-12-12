# Wave 331：Part D-2 点路径对象展开 Lint 上线与全仓推广

## 1. 目标与边界

- **前置依赖**：Wave 330 已完成 `Part D-1`（`string ==`、`scalar_*` 常量替换与 §4 规范文档同步）。本波执行 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) **Part D (2/2)**，实现点路径对象展开 `{ ...s, a.b: v }` 默认硬门禁并全仓清理 ≥2 层嵌套对象展开，全部验收通过后勾选 `todos_self_hosted.md` 第 147/155 行与方案 §7 第 226 行 `[x]` 收口。
- **范围约束**：严格不动 `.zig` 生产源码（`PROD_ZIG NET=0`）；复用 `w314-stage3` 执行 Tier 1 快验；基于 `packages/lint/src/syntax/style/shortcut/` AST 遍历结构化识别与 span 级改写，严禁正则替换。

## 2. 改动明细（`packages/` 修改 `653` 文件 + 新增 `1` 文件，`+3,032 / -7,018`，`PROD_ZIG NET=0`）

1. **新增点路径对象展开 AST Lint 规则与单元测试**：
    - 新增 [nested_spread.zx](../../../packages/lint/src/syntax/style/shortcut/nested_spread.zx) 并接入 [collect.zx](../../../packages/lint/src/syntax/style/shortcut/collect.zx)（仅检查 ZX 文件，跳过 RX 文件）：识别以索引 `0` 展开纯粹路径基底 `{ ...s, a: { ...s.a, b: v } }` 且无重复展开与兄弟键冲突的 ≥2 层嵌套展开，给出 `error[shortcut]: ... use dot-path object spread`。
    - 在 [shortcut_lint_test.zig](../../../packages/test/tests/ergonomics/shortcut_lint_test.zig) 新增正例（含简写字段、多级嵌套、带前置成员、无冲突路径）与 ZX/RX 反例测试，`test-shortcut-lint`（`SHORTCUT_LINT_OK`）全绿。
2. **先试点后全仓改写点路径对象展开（零正则 AST span 多轮内层向外交替剥离）**：
    - 试点范围：`packages/cli/src`（3 文件）、`compiler/src/zx/analysis/analyzer/{collections,expressions/objects}`（共 23 文件 35 处），编译 `w331-stage1` 验证 `smoke_stage1.py`（`10.28s / 248MB / 11.47MB`）及 6 清单 `OWNERSHIP_AUDIT=0`。
    - 全仓扩面：`packages/compiler/src` 与 `packages/genz/src`（`MODIFIED_TOTAL=628`，共 3 轮内层优先结构化改写 `1,334 -> 215 -> 6 -> 0` 处，`0` 跳过）并通过 `zxc fmt --write` 统一格式。
    - 提取 4 处边界抽离：
        - `packages/compiler/src/zx/frontend/parser/expressions/grammar/condition/resume.zx`：点路径展开加宽键名后将单行三元拆出 `const root_index`，消除跨行三元 lint 告警。
        - [prepare_context.zx](../../../packages/compiler/src/zx/analysis/analyzer/iteration/prepare_context.zx) 与 [resume_syntax.zx](../../../packages/cli/src/cli/lint/semantic/resume_syntax.zx)：流敏感收窄后的可选对象字段（`ReadonlyState?`、`Walk?`）抽离局部 `const readonly` / `const next_continuation: Walk`。
        - [binding_columns.zx](../../../packages/compiler/src/rx/analysis/program/capture/binding_columns.zx)：`SymbolColumns`（`Symbols.Omit("names")`）增补 `names` 拓宽为 `Symbols`，抽离 `const symbols: Symbols = { ...prefix.symbols, names }`。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                                                     | 实测结果                                                                                                                            |
| :-------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w331-stage1`）      | `scripts/smoke_stage1.py --bin w331-stage1`                                                                                                                     | **`wall=10.20s` / `max_rss=248MB` / `bin=11.82MB`**（`infer 4746ms / emit 4149ms / write 292ms`，`9348` 模块，`STAGE1_SMOKE=PASS`） |
| 6 清单普查复核 + 所有权审计       | 重建 `cli`/`pkgs` 后跑 `w331-stage1` + `ZXC_REPORT_SEMANTIC_SHORTCUTS` + `ZXC_CHECK_OWNERSHIP=1`                                                                | **6/6 清单保持 `linear_search=0`、`narrow_append=0`、`byte_magic=0` 且 `[ownership-audit] total=0`**                                |
| 7 清单未引用检查（`w331-stage1`） | `scripts/report_unreferenced.py --bin w331-stage1 --fail-on-findings`                                                                                           | **`manifests=7 files=0 exports=0`**（`reachable=11949/12004`）                                                                      |
| 编译器 / CLI / Pkgs / Lint / Node | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build、6 包 `zxc lint --max-lines 2000` | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · `PKGS_BUILD=PASS` · `LINT_6_PKGS=0 errors`**                                           |
| `packages/test` 全套回归          | `test-arena`（`ReleaseSafe`）+ `test-verification` + Batch B（13 套）+ Batch C（12 套，`ReleaseSmall`）                                                         | **全部 26 套干净套件全绿（`BATCH_B_DONE` + `BATCH_C_DONE`）**                                                                       |
| 仓规与硬门禁审计                  | `test_repo_rules`（`26/26 OK`）+ `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve`                       | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**                                                                                   |
