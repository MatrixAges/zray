# Wave 328：Part C3-c (1/2) 纯线性查找 `loop` 语义 Lint 与 `core`/`lint`/`cli` 清零迁移

## 1. 目标与边界

- **前置依赖**：Wave 323–327 已依次关闭 `Part C2-a/b`（字面量与 `u8` 字节魔数）与 `Part C3-a/b`（`narrow_append` 6 清单全面归零）。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C3.3–§C3.6（`todos_self_hosted.md` 第 154 行收口前置子项），上线语义级纯线性查找 `loop` 检测规则并按规模阈值率先清零 `core`/`lint`/`cli` 全部命中。
- **范围约束**：严格不动 `.zig` 生产源码（`PROD_ZIG NET=0`）；复用 `w314-stage3` 执行 Tier 1 快验；因 6 清单普查命中总文件数为 `59`（`> 55` 阈值），本波先完成 `pkgs`/`core`/`lint`/`cli` 清零，保留 `genz`（`15f/19`）与 `compiler`（`28f/30`）于 Wave 329 收口并届时再勾选 `todos_self_hosted.md` 第 154 行。

## 2. 改动明细（`packages/` 17 修改 + 2 新增，`.zx`/测试 `+375/-361` 含新增 2 文件，`PROD_ZIG NET=0`）

1. **`packages/lint/src/semantic/shortcut/` 语义规则上线与回归测试（4 源码 + 1 测试文件）**：
    - 新增 `search_cond.zx`（在 `model.zx` 导出 `SearchSpec`）与 `linear_search.zx` 并接入 `collect.zx`：识别 2 字段状态机 `loop`（`index = 0`，`found = false | null`，单条件与顺序边界检查、`+1` 单步推进，且支持解包外层捕获 `Scope`）；通过 `callUsesIdx` 守卫精确豁免需将整数下标直接传入辅助调用的索引循环（如 `narrow_append.zx:310` 的 `validSpan(req, s.row)`），杜绝 `.some`/`.findIndex` 无法传参时的误报。
    - 在 `packages/test/tests/ergonomics/shortcut_lint_test.zig` 新增正例/负例回归测试，覆盖纯查找 `loop` 检出与多状态、并行数组、非单位步长、`helper_with_idx` 及现代集合方法豁免（`10/10` 全绿）。
2. **`core` / `lint` / `cli` 纯线性查找 `loop` 全量迁移（14 文件 `19` 处命中 -> `0`）**：
    - `packages/core/src/store_table/find.zx`（`1` 处 -> `in.paths.indexOf(in.identity)`）。
    - `packages/lint/src/`（`3` 文件 `7` 处 -> `0`）：`imports/plan/plan.zx`（`2` 处 `.comments.some(...)`）、`source/merge.zx`（`2` 处 `in.ordered.some(...)`）、`syntax/style/header.zx`（`3` 处迁至 `.findIndex(...)` 并提取 `privateFunctionIssue` 私有辅助函数）。
    - `packages/cli/src/`（`10` 文件 `11` 处 -> `0`）：`command/scope/select.zx`（`.findIndex`）、`lru/extract_digest.zx`（`.findIndex` + `candidateDigest`）、`lru/{list_stale,manifest}.zx`（`.includes`）、`library/retirement/search.zx`（`.some`）、`rx/checking/function/has_delegate.zx`（`.some`）、`standard/existing.zx`（`.some || .some`）、`standard/select.zx`（`.includes`）、`toolchain/workflow/find_library.zx`（`.find` + `hasLibrary`）、`watch/driver/watch_paths.zx`（`bytes.indexOfAny(..., b"/\\").isNotNull`）。
    - 重建 `cli`/`pkgs` 后全仓 6 清单复查：`pkgs=0`、`core=0`、`lint=0`、`cli=0`；余 `genz`（`15` 文件 `19` 处）与 `compiler`（`28` 文件 `30` 处）留待 Wave 329 收口。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                                                     | 实测结果                                                                                                                                                                    |
| :-------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w328-stage1`）      | `scripts/smoke_stage1.py --bin w328-stage1`                                                                                                                     | **`wall=10.72s` / `max_rss=247MB` / `bin=11.46MB`**（`infer 4731ms / emit 4088ms / write 277ms`，`9347` 模块，`STAGE1_SMOKE=PASS`）                                         |
| 6 清单普查复核 + 所有权审计       | 重建 `cli`/`pkgs` 后跑 `w328-stage1` + `ZXC_REPORT_SEMANTIC_SHORTCUTS` + `ZXC_CHECK_OWNERSHIP=1`                                                                | **`linear_search`: `pkgs=0 / core=0 / lint=0 / cli=0`**（余 `genz 15f/19`、`compiler 28f/30`）；6 清单 `narrow_append=0`、`byte_magic=0` 且 **`[ownership-audit] total=0`** |
| 7 清单未引用检查（`w328-stage1`） | `scripts/report_unreferenced.py --bin w328-stage1 --fail-on-findings`                                                                                           | **`manifests=7 files=0 exports=0`**（`reachable=11948/12003`）                                                                                                              |
| 编译器 / CLI / Pkgs / Lint / Node | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build、6 包 `zxc lint --max-lines 2000` | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · `PKGS_BUILD=PASS` · `LINT_6_PKGS=0 errors`**                                                                                   |
| `packages/test` 全套回归          | `test-arena`（`ReleaseSafe`）+ `test-verification` + Batch B（13 套）+ Batch C（12 套，`ReleaseSmall`）                                                         | **全部 26 套干净套件全绿（含 `test-shortcut-lint` `10/10`、`BATCH_B_DONE`、`BATCH_C_DONE`）**                                                                               |
| 仓规与硬门禁审计                  | `test_repo_rules`（`26/26 OK`）+ `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve`                       | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**                                                                                                                           |
