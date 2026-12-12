# Wave 332：A-2 文件内私有纯函数单目录试点吸收（`rx/analysis/program/statements/traversal`）

## 1. 目标与边界

- **前置依赖**：Wave 331 完成 `Part D-2` 并收口 [zx_union_switch_literals_find_plan.md](../../zx_union_switch_literals_find_plan.md)。本波执行 [ZX 文件内私有纯函数 + 内建结构化遍历原语 walk 执行计划](../../zx_private_helpers_and_walk_plan.md) **A-2 单目录试点**，基于静态模块图全仓入度分析（ZX + RX 跨包检索），将 `packages/compiler/src/rx/analysis/program/statements/traversal/` 下全部 `deg = 1` 单一 `.zx` 消费者 helper 吸收为其所属 `.zx` 文件的私有函数并物理删除原文件。
- **范围约束**：不混入 `B-2`（`walk` 状态机迁移）；严格不动 `.zig` 生产源码（`PROD_ZIG NET=0`）；4 个宿主 `.zx` 文件均遵守 `zxc lint` 默认 240 行上限与私有函数排布规范；复用 `w314-stage3` 执行 Tier 1 快验。

## 2. 改动明细（删除 `8` 文件 · 修改 `4` 文件 · `PROD_ZIG NET=0`）

1. **吸收 `8` 个入度 `1` 单一消费者 helper 至对应 4 个 owner 并物理 `git rm`**：
    - [advance.zx](../../../packages/compiler/src/rx/analysis/program/statements/traversal/advance.zx)（`182 -> 188` 行）：吸收 `update_saved.zx` 为私有函数 `updateSaved(saved, scope, closing)`，删除 `update_saved.zx`（`20` 行）。
    - [record.zx](../../../packages/compiler/src/rx/analysis/program/statements/traversal/record.zx)（`48 -> 55` 行）：吸收 `end_unit.zx` 为私有函数 `endUnit(units, layout, unit)`，删除 `end_unit.zx`（`24` 行）。
    - [step.zx](../../../packages/compiler/src/rx/analysis/program/statements/traversal/step.zx)（`43 -> 97` 行）：吸收 `finish.zx`（`33` 行）、`open_case.zx`（`20` 行）、`open_task.zx`（`14` 行）为私有函数 `finish` / `openCase` / `openTask`，删除该 3 文件。
    - [walk.zx](../../../packages/compiler/src/rx/analysis/program/statements/traversal/walk.zx)（`112 -> 181` 行）：吸收 `initial.zx`（`25` 行）、`call_end.zx`（`22` 行）、`enter.zx`（`41` 行）为私有函数 `initial` / `callEnd` / `enter`，删除该 3 文件。
2. **目录量化对照**：
    - 试点前：`33` 文件（`.zx` `27` + `.rx` `6`）、`1,766` 总行（`.zx` `1,138` 行）、`.zx` `import` `85` 行。
    - 试点后：`25` 文件（`.zx` `19` + `.rx` `6`，**`-8` / `-24.2%`**）、`1,703` 总行（`.zx` `1,075` 行，**`-63` 行**）、`.zx` `import` `60` 行（**`-25` / `-29.4%`**）。
    - 4 个修改文件通过默认无豁免 `zxc lint`（240 行上限，最大 `advance.zx` `188` 行，0 warning / 0 error）。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                                                     | 实测结果                                                                                                                            |
| :-------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w332-stage1`）      | `scripts/smoke_stage1.py --bin w332-stage1`                                                                                                                     | **`wall=10.86s` / `max_rss=247MB` / `bin=11.82MB`**（`infer 4684ms / emit 4123ms / write 300ms`，`9340` 模块，`STAGE1_SMOKE=PASS`） |
| 6 清单普查复核 + 所有权审计       | 重建 `cli`/`pkgs` 后跑 `w332-stage1` + `ZXC_REPORT_SEMANTIC_SHORTCUTS` + `ZXC_CHECK_OWNERSHIP=1`                                                                | **6/6 清单保持 `linear_search=0`、`narrow_append=0`、`byte_magic=0` 且 `[ownership-audit] total=0`**                                |
| 7 清单未引用检查（`w332-stage1`） | `scripts/report_unreferenced.py --bin w332-stage1 --fail-on-findings`                                                                                           | **`manifests=7 files=0 exports=0`**（`reachable=11941/11996`）                                                                      |
| 编译器 / CLI / Pkgs / Lint / Node | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build、6 包 `zxc lint --max-lines 2000` | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · `PKGS_BUILD=PASS` · `LINT_6_PKGS=0 errors`**                                           |
| `packages/test` 全套回归          | `test-arena`（`ReleaseSafe`）+ Batch B（13 套）+ Batch C（12 套，`ReleaseSmall`）                                                                               | **全部 26 套干净套件全绿（`BATCH_B_DONE` + `BATCH_C_DONE`）**                                                                       |
| 仓规与硬门禁审计                  | `test_repo_rules`（`26/26 OK`）+ `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve`                       | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**                                                                                   |
