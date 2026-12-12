# Wave 333：修复 `walk` 合成 `"$WalkStep"` 标签联合多模块 / RX 共享上下文结构化合并

## 1. 目标与问题定位

- **暴露根因**：在试跑 `canonical/scopes/` `B-2` `walk` 试点时，`w314-stage3` 在 `mixed.zig -> source.zig -> source/workflow/host.zig -> semantic/merging/append.zx` 中因 `step_types.zx` 为内置 `walk` 合成的匿名 `Kind.TaggedUnion`（`label: "WalkStep"`）没有 nominal origin（`origin_indices[index] == 0`），命中 `Status.MissingOrigin` 报错 `walk.zx:1:1: module: source module body cannot be linked to its shared compilation context`。原有 `walk_test.zig` 仅覆盖单模块 `analyzeProject("main.zx")`，未经过跨模块共享上下文合并与 RX 混合工程链接。
- **本波收口边界**：严格不动 `.zig` 生产源码（`PROD_ZIG NET=0`）；已将完整 `canonical/scopes/` 迁移补丁（已过默认 240 行 lint）归档至会话 scratch `w333-scopes-walk.patch` 并还原 `scopes/`，本波专注修复编译器结构化合并与去重逻辑并补齐多模块及 RX 共享上下文回归测试，待 Wave 334 Tier 2 晋升新 `stage0` 后于 Wave 335 立即合入 `scopes/` 试点。

## 2. 改动明细（`7` 个 `.zx` 文件 + `1` 个测试文件，`+403 / -16`，`PROD_ZIG NET=0`）

1. **统一合成标签常量与 `step_types` 标记**：
    - 在 [const.zx](../../../packages/core/src/type_table/const.zx) 新增 `export const walk_step_label: string = "$WalkStep"`，并在 [step_types.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/traversal/walk/step_types.zx) 改用 `label: walk_step_label`。
2. **结构化合并、哈希与 nominal 校验豁免**：
    - [append.zx](../../../packages/compiler/src/zx/analysis/semantic/merging/append.zx) 与 [append_recursive.zx](../../../packages/compiler/src/zx/analysis/semantic/merging/append_recursive.zx)：仅当 `Kind.TaggedUnion` 的标签不为 `walk_step_label` 时视作 nominal 类型，避免触发 `MissingOrigin` 拒接，并收紧前向分支条件。
    - [find.zx](../../../packages/compiler/src/zx/analysis/semantic/types/find.zx) 与 [hash.zx](../../../packages/compiler/src/zx/analysis/semantic/types/index/hash.zx)：放行 `label == walk_step_label` 的 `Kind.TaggedUnion` 走结构化查找与字段哈希（按 `field_names` + `field_types` 混合），实现相同结果/载荷形状的 `"$WalkStep"` 跨模块结构化去重且不同形状严格隔离。
    - [nominal.zx](../../../packages/compiler/src/zx/modules/compiled/validation/nominal.zx)：对 `label == walk_step_label` 的合成 `Kind.TaggedUnion` 豁免 compiled validation nominal origin 检查。
    - 7 个 `.zx` 文件均通过默认严格 `zxc lint`（0 warning / 0 error）。
3. **多模块与 RX 共享上下文回归测试**：
    - 在 [walk_test.zig](../../../packages/test/tests/language/walk_test.zig) 新增 3 项回归验证并运行通过：（1）多模块 ZX 工程导入使用 `walk` 的子模块并编译执行；（2）同一工程中相同 `(u64)` 形状去重与不同 `(bool)` 形状隔离并双双正确执行；（3）RX 模块经 `analysis.project.infer` 同时调用多个使用 `walk` 的 ZX 模块并通过 `validateIr` 与 `emitBundle`。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                                                     | 实测结果                                                                                                                            |
| :-------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------- |
| `test-walk` + `test-library-link` | `packages/test` 新增多模块 / 去重 / RX 共享上下文 3 项回归                                                                                                      | **`WALK_AND_LIBRARY_LINK_OK`**（首次运行全绿）                                                                                      |
| Stage1 冒烟（`w333-stage1`）      | `scripts/smoke_stage1.py --bin w333-stage1`                                                                                                                     | **`wall=10.90s` / `max_rss=248MB` / `bin=11.82MB`**（`infer 4672ms / emit 4103ms / write 320ms`，`9340` 模块，`STAGE1_SMOKE=PASS`） |
| 6 清单普查复核 + 所有权审计       | 重建 `cli`/`pkgs` 后跑 `w333-stage1` + `ZXC_REPORT_SEMANTIC_SHORTCUTS` + `ZXC_CHECK_OWNERSHIP=1`                                                                | **6/6 清单保持 `linear_search=0`、`narrow_append=0`、`byte_magic=0` 且 `[ownership-audit] total=0`**                                |
| 7 清单未引用检查（`w333-stage1`） | `scripts/report_unreferenced.py --bin w333-stage1 --fail-on-findings`                                                                                           | **`manifests=7 files=0 exports=0`**（`reachable=11941/11996`）                                                                      |
| 编译器 / CLI / Pkgs / Lint / Node | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build、6 包 `zxc lint --max-lines 2000` | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · `PKGS_BUILD=PASS` · `LINT_6_PKGS=0 errors`**                                           |
| `packages/test` 全套回归          | `test-arena`（`ReleaseSafe`）+ Batch B（13 套）+ Batch C（12 套，`ReleaseSmall`）                                                                               | **全部 26 套干净套件全绿（`BATCH_B_DONE` + `BATCH_C_DONE`）**                                                                       |
| 仓规与硬门禁审计                  | `test_repo_rules`（`26/26 OK`）+ `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve`                       | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**                                                                                   |
