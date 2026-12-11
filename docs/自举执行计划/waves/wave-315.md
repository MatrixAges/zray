# Wave 315：`packages/genz/src/analysis/facade/` 标签联合 RX `<Switch>` 迁移（Part C1.4 第 1 批）

## 1. 目标与边界

- **前置依赖**：Wave 314 修复 `genz` 唯一性分析标签联合载荷 `Field` 投影越界并晋升 `w314-stage3` 引导器；本波严格承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C1.4，将 `packages/genz/src/analysis/facade/` 全部分发门面迁至 RX `<Switch on={$in}>` + `$in.<Variant>` 流敏感收窄 + `Response.<Variant>(...)` 构造，并物理删除全套 `unwrap_*` / `wrap_*` / `request_op` / `empty_response` / `group.zx` 胶水文件与冗余 `export enum Op`。
- **范围约束**：保持对外 Zig `Request` / `Response` ABI 100% 不变（`PROD_ZIG NET=0`）；保持 Tier 1 快验，复用 `w314-stage3` 引导器。

## 2. 改动明细（110 个文件，`+275/-1,671` 行，`PROD_ZIG NET=0`）

1. **7 个门面 `.rx` 重写为标签联合 `<Switch on={$in}>` 分派**：
    - `packages/genz/src/analysis/facade/analysis.rx`、`dispatch_lowering.rx`、`dispatch_types.rx`、`dispatch_uniqueness_visit.rx`、`emit.rx`、`execution.rx`、`execution_heavy.rx`。
    - 保留全部 3 个窄子分派器（`dispatch_lowering` / `dispatch_types` / `dispatch_uniqueness_visit`）及 `{ value: $ctx.<step> }` 包装变体返回形状，完全消除 `<Call fn="*/request_op">` 与 `<If on={$ctx.unwrap_*}>` 样板跳转。
2. **清理 4 个 `*_model.zx` 冗余 `Op` 枚举与 2 个 `*_response.zx` 孤立别名**：
    - 移除 `analysis_model.zx`、`emit_model.zx`、`execution_model.zx`、`execution_heavy_model.zx` 中的 `export enum Op`。
    - 清理因删除 `wrap_*.zx` 而不再被引用的 4 个顶层响应别名：`analysis_response.zx` 中的 `UniquenessMemoDiskInspectResponse` / `UniquenessVisitReuseResponse` / `AbiDefinitionsResponse` 与 `execution_response.zx` 中的 `SharedStateResponse`。
3. **物理 `git rm` 全部 83 个门面胶水文件**：
    - `analysis_tagged/`（30 个）、`group.zx`（1 个）、`emit_tagged/`（22 个）、`exec_tagged/`（26 个）、`exec_heavy_tagged/`（4 个），总计 **83 个文件**整文件清除。
4. **清零 `unwrap_*` 拆除后暴露的 14 处潜伏 `borrowed_input` 读写游标冲突（`+0` `BorrowingText` 悬垂风险）**：
    - 在标量切片与 AST `StatementSpan` 游标处补全显式 `copy(...)`：`next_operand.zx`（仅对标量切片 `bindings.values` / `bindings.references` / `cursor.prior` 用 `copy(...)`，对 `BorrowingText` 文本外层列表 `bindings.names` 改用 `empty_names.concat(bindings.names)` 浅拼接以保留 `retainText` 长寿命字符指针）、`iteration.zx`、`object/fields.zx`、`record_list_operand.zx`、`sequence_operand.zx`、`precondition/execute/advance.zx`、`simd/execute/literal_value.zx`、`state/locals/add.zx`、`call/mat_in.zx`、`map/advance.zx`、`string_append/advance.zx`、`batch/place.zx`、`cold_revise.zx`、`collect_replacements.zx`。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w315-stage1`）      | `scripts/smoke_stage1.py --bin w315-stage1`                                                                                     | **`wall=9.70s` / `max_rss=249MB` / `bin=11.41MB`**（`infer 4822ms / emit 4016ms / write 274ms`，`STAGE1_SMOKE=PASS`）                                     |
| 6 清单所有权审计（`w315-stage1`） | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `exit=0, [ownership-audit] total=0`**                                                                                                      |
| 7 清单未引用检查（`w315-stage1`） | `scripts/report_unreferenced.py --bin w315-stage1 --fail-on-findings`                                                           | **`manifests=7 files=0 exports=0`**（`reachable=12376/12431`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                     |
