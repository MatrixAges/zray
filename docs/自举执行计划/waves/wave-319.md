# Wave 319：编译器剩余与 `genz` 内部分派标签联合 RX `<Switch>` 迁移（Part C1.4 第 5 批）

## 1. 目标与边界

- **前置依赖**：Wave 315–318 已完成 `genz/compiler` 全部 8 个顶层门面向 `<Switch on={$in}>` 迁移（累计物理删除 385 个门面胶水文件）。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C1.4 第 5 批，彻底清零 `packages/compiler/` 最后两簇内部标签联合胶水（`rx/analysis/project/{prepare/flow,workflow/infer}`），并同步迁移 `packages/genz/src/analysis/{scope/bindings,transform/execute}/` 两簇内部分派。
- **范围约束**：保持外部 Zig ABI 100% 不变（保留 `prepare/flow/model.zx` 中 `Outcome.Empty(bool)`）；`PROD_ZIG NET=0`；复用 `w314-stage3` 引导器执行 Tier 1 全量快验。

## 2. 改动明细（`packages/` 共 63 个文件，`+391/-1,218` 行，物理删除 **49** 个胶水文件，净少 48 个文件，`PROD_ZIG NET=0`）

1. **`packages/compiler/` 内部标签联合清零（32 个胶水文件删除）**：
    - `rx/analysis/project/prepare/flow/`：重写 `run.rx`（穷举 8 变体 `<Switch on={$in}>`）、`start.rx` 与 `visit.rx`，移除 `model.zx` 中冗余 `RequestKind` 枚举（保留 `Outcome.Empty(bool)`），物理 `git rm` `tagged/` 全部 **19** 个胶水文件；新增 `visit_state.zx` 在进入 `visit.rx` `<Loop>` 前一次性浅/标量脱离 `cursors`/`plan.kinds`/`plan.items`（零循环内重拷贝），并在 `append.zx` 使用非可变浅层 `empty.concat(...).value` 消除 3 处新暴露的所有权冲突。
    - `rx/analysis/project/workflow/infer/`：重写 `run.rx` 为穷举 6 变体 `<Switch on={$in}>`，物理 `git rm` `request_kind.zx` 与 12 个 `unwrap_*`/`wrap_*.zx`（**13** 个胶水文件）。
2. **`packages/genz/src/analysis/{scope/bindings,transform/execute}/`（17 个胶水文件删除）**：
    - `scope/bindings/`：重写 `run.rx` 为 4 变体 `<Switch on={$in}>`，物理 `git rm` `request/`（5）与 `outcome/prepared.zx`（1）；在 `iteration_complete.zx`、`skip_binding.zx`、`advance.zx`、`publish_binding.zx` 与 `value/locals/{register,scope/resolved}.zx` 显式标量 `copy(...)` 与 `u8[][]` 浅拷贝，清零 3 处新暴露的 `subsequent_ref`/`borrowed_input` 冲突。
    - `transform/execute/`：重写 `run.rx` 为 5 变体 `<Switch on={$in.phase}>` + 嵌套 `<Switch on={$in.phase.Receipt.work.kind}>`（`Scalar`/`Simd`/`Sort`），物理 `git rm` `phase/`（5）、`work/{tag,unwrap_*}.zx`（4）与 `outcome/{scope,sort_worker}.zx`（2）。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w319-stage1`）      | `scripts/smoke_stage1.py --bin w319-stage1`                                                                                     | **`wall=10.77s` / `max_rss=246MB` / `bin=11.39MB`**（`infer 4706ms / emit 4016ms / write 268ms`，`9425` 模块，`STAGE1_SMOKE=PASS`）                       |
| 6 清单所有权审计（`w319-stage1`） | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `exit=0, [ownership-audit] total=0`**                                                                                                      |
| 7 清单未引用检查（`w319-stage1`） | `scripts/report_unreferenced.py --bin w319-stage1`                                                                              | **`manifests=7 files=0 exports=0`**（`reachable=12026/12081`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                     |
