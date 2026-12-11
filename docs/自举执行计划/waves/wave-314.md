# Wave 314：修复 `genz` 唯一性分析标签联合载荷投影越界并晋升 `w314-stage3` 引导器

## 1. 根因诊断与修复范围

- **触发试点与根因**：在按 `docs/zx_union_switch_literals_find_plan.md` §C1.4 对 `packages/genz/src/analysis/facade/dispatch_lowering.rx` 实施标签联合 `<Switch on={$in}>` 试点时，`w310-stage3` 在编译 `main.json` 阶段触发 `ownership body visit failed: IndexOutOfBounds`（`packages/genz/src/zx/uniqueness/program/visits.zig:475`）。经最小 A/B 隔离验证，仅 `<Switch>` + `<Default>` 可正常编译（`EXIT=0`），一旦在 `<Case>` 内向 `<Call>` 传入带堆/复合所有权字段的收窄载荷 `$in.<Variant>`（编译器按 `ExpressionKind.Field` 编码、`target` 类型为 `Kind.TaggedUnion`），`uniqueness` 即越界崩溃。原因在于 `slots/{facts,layout}.zx` 中 `Kind.TaggedUnion` 保持不透明空表（`layout.offsets[union] == []`），而 `flow/body/offset.zx` 与 `function/levels/member.zx`（经 `projection.zx`）未像 `loop_copy/step_slot.zx` / `sites/projection_range.zx` 一样先校验变体下标范围。
- **波次原则**：按 `AGENTS.md` 执行修复与 Tier 2 晋升闭环（先回退全部试点改动，禁止与 C1.4 大范围删改混波；C1.4 留待基于新 `stage0` 的 Wave 315 推进）。

## 2. 改动明细

1. **修复 `packages/genz/src/analysis/uniqueness/` 越界投影（11 个 `.zx` 文件，`PROD_ZIG NET=0`）**：
    - `flow/body/offset.zx`：输出类型改为 `u32?`，在访问 `layout.offsets[return_input][index]` 前校验 `index >= offsets.length` 并返回 `null`。
    - `flow/body/step.zx`、`flow/body/reference.zx`：当 `offset(...)` 返回 `null`（即 `TaggedUnion` 载荷投影）时，按 `Definition.Unknown` 同构语义返回 `{ ...state, every: true }`。
    - `function/levels/projection.zx`：输出类型改为 `Request?`，在调用 `member(...)` 前校验 `index >= layout.offsets[owner].length` 并返回 `null`。
    - 更新全部 7 个调用方（含 `empty_walk.zx` 两处调用点）：`function/demand/trace.zx`、`function/levels/visit/{resolve,reference}.zx`、`function/transfer/{empty_walk,peel_target,qualify,reference_step}.zx`；全部改动均通过 `zxc fmt --write` 与默认硬门禁 `zxc lint --max-lines 2000`。
2. **新增复合所有权载荷 E2E 回归测试（`packages/test/tests/rx/union_switch_test.zig`）**：
    - 新增 `test "rx/union-switch: owned aggregate payloads (list/string/struct) through Switch Call and Default"`，覆盖含 `u64[]` + `string` 复合结构变体经过 RX `<Switch>` -> `<Call>`（`$in.Items` / `$in.Label`）与 `<Default>` 分支的编译、唯一性检查、Zig 生成与运行期求值。

## 3. 验证与 Tier 2 不动点数据

| 检查项                             | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                                                                                                  |
| :--------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 现场 `dispatch_lowering.rx` 复现例 | 使用 `w314-stage1` 编译完整 5 分支 C1 `dispatch_lowering.rx`（验证后完整还原）                                                  | **`EXIT=0`**（修复前稳定 `-6` 崩溃：`IndexOutOfBounds`）                                                                                                                                                                                  |
| Tier 2 三阶段不动点                | `w314-stage1`（`w310-stage3`）→ `w314-stage2` → `w314-stage3`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）             | **`w314-stage2 == w314-stage3` 逐字节 SHA-256 一致**：`c901f0569928ad7b03fbafc60c656a063c3a134731e386b267fb4133fc9edd35`（`11.39 MB`）                                                                                                    |
| Stage 冒烟（`w314-stage1` / `3`）  | `scripts/smoke_stage1.py --bin w314-stage1` 与 `--bin w314-stage3`                                                              | **`stage1: 10.89s / 251MB / 11.39MB`** · **`stage3: 10.29s / 252MB / 11.39MB`**（`STAGE1_SMOKE=PASS`）                                                                                                                                    |
| 6 清单所有权审计（`w314-stage3`）  | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `rc=0, [ownership-audit] total=0`**                                                                                                                                                                                        |
| 7 清单未引用检查（`w314-stage3`）  | `scripts/report_unreferenced.py --bin w314-stage3 --fail-on-findings`                                                           | **`manifests=7 files=0 exports=0`**（`reachable=12459/12514`）                                                                                                                                                                            |
| 编译器 & CLI & `packages/test`     | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 25 套干净 `packages/test`（24 `ReleaseSmall` + `test-arena` `ReleaseSafe`）+ `test-verification`（8+31+74）全绿**（另有 `test-rx-task-output` 34/36 既有历史基线 2 项未改，同 Wave 210–279） |
| 仓规与硬门禁审计                   | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                                                                                                     |
