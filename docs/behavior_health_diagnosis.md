# 行为健康诊断

- **最新更新时间**：`2026-12-21 17:07`
- **当前状态**：**需纠偏（提交前必须清理 `node --test` 误跑造成的 127 处工作树污染、补查 `Batch A` 失败项，并合入 `DX-21` 栈溢出待办；勿切新会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 立即纠偏指令（提交 `DX-20` 前必做）

1. **清理 `node --test` 误跑导致的 127 处工作树污染（`16:57:08–16:57:10`）**：
    - 原因：前次误执行 `node --test packages/test/tests/ergonomics/doc_examples_drift_test.ts -- "$ZXC" "$ROOT"`，Node.js 将 `"$ROOT"` 当作目录遍历执行了 `docs/2026-10-03..06/` 与 `packages/test/src/generate_*.ts` 下的旧生成脚本（与历史事故 `111ff8dfc` 同类）。
    - 实证影响：工作树现存 **127 处**非 `DX-20` 脏变更——**96** 个被旧生成器改写的 `packages/test/tests/built_ins/**` 文件、**4** 个被改写的 `packages/test/tests/language/**` 文件（`comparison/whitespace.zx`、`conditional/boolean.zx`、`match/scalar_types.jsonl`、`types/object_fields/cases.jsonl`）、**19** 个未跟踪 `docs/2026-10-06/字符串空尾与常量回调原文适配/**` 草稿目录及 **8** 个未跟踪 `packages/test/tests/language/expressions/**` 文件（时间戳均为 `12-21 16:57`）。
    - 操作：严禁把这些文件带入提交；先确认 `packages/compiler/`、`packages/genz/`、`packages/test/tests/ergonomics/dx123_diagnostics_test.zig` 与 `plan-561.md` 不受影响后，执行 `git checkout -- packages/test/tests/built_ins packages/test/tests/language` 并删除上述 `16:57` 生成的 `docs/2026-10-06/字符串空尾与常量回调原文适配/草稿/` 与 8 个未跟踪测试文件（随后复核 `git status --short` 仅余 `DX-20` 改动）。以后运行文档漂移测试一律直接调用 `node packages/test/tests/ergonomics/doc_examples_drift_test.ts "$ZXC" "$ROOT"`，**严禁使用 `node --test ... -- "$ROOT"`**。
2. **补查并跑通 `verify_tier1.py` `[9/13] packages/test Batch A` 失败项**：
    - 实证：`verify_tier1.py` 在 `[9/13] packages/test Batch A` 退出码 `1`（`compile-rx-io (workflow.zxlib) failure` / `FAIL (TestExpectedEqual)`），后续仅补跑了 `--skip-core --skip-tests` 跳过该失败项。
    - 操作：清理完上述 127 处测试污染后，单独重跑 `packages/test Batch A`（`test-rx-runtime` / `compile-rx-io`），确认是测试夹具污染导致还是真实回归；未转绿前严禁提交。
3. **继续推进节奏提醒**：
    - `DX-19`（`c2309f697`，空闲 3× smoke `10.97s / 10.91s / 10.94s`，均值 **`10.94s`**）与 `DX-20`（`w561-stage3`，空闲 3× smoke `11.00s / 10.99s / 10.95s`，均值 **`10.98s`**）性能稳健，均远低于 `12.0s / 1200 MB` 红线。`DX-20` 按上述要求收口后，尽快切入 `SH-0` + `SH-2` 里程碑 A（`>= 3,000` 生产 `.rx`/`.zx` 新增行），避免持续停留在纯清理小波。

## 2. `(g)` 源码深挖新增待办（请合入 `docs/todos_self_hosted.md` `DX-*` 章节）

> 并发安全说明：因活跃会话正处于收口阶段，监控员未直接修改 `docs/todos_self_hosted.md`；请在提交 `DX-20` 时或下一轮计划前将以下条目原样合入 `docs/todos_self_hosted.md`（不带波次编号，无新公开语法）：

- [ ] `DX-21`：修复线性顺序 `StateUpdate` 语句块导致 `zxc check`/`emit` 在 ~300–400 条语句即栈溢出崩溃（归类：**已有能力的局部缺陷**，零新公开语法）：（1）实证现象：`ReleaseSafe` `zxc check` 与 `zxc emit` 编译仅含 400–525 条顺序 `s.i += 1` 的 `loop { next: s => { ... } }` 时触发栈守卫页 `Segmentation fault`（`exit -6`，地址 `0x16...`；`n=300` 通过、`n=400` 崩溃，即使显式注解 `const empty: u32[] = []` 仍崩溃），而改写为 35 分支 × 18 语句 `switch`（630 语句）可通过；（2）已核实源码边界：`packages/compiler/src/zx/frontend/parser/expressions/parse_state_block.zx:19-29` 与 `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/run_walk.zx:14-34` 均为显式 `loop` 迭代，但 `packages/compiler/src/zx/analysis/analyzer/iteration/update/replace.zx:19-63` 与 `aggregate.zx:47-95` 对每次 `s.i += 1` 都基于上一版 `parent` 构造全字段投影的新 `Object` 节点（产生深度随语句数线性增长的不可变表达式链）；（3）第一性原理改法：先用带栈追踪的有界复现定位 `n=400` 实际溢出的递归函数帧（重点核查 `ir/canonical/refinement`、`expressions` DAG 遍历与 `genz` 下降），改为显式栈/循环迭代或在线性 `StateBlock` 内压平连续字段更新，严禁用“改成 `switch`”绕过；（4）验证口径：将 `dx123_diagnostics_test.zig` 中的大语句块用例恢复/新增 525 条以上纯顺序 `s.i += 1` 回归测试并确保 `zxc check`/`emit` 均通过且不回退 `smoke_stage1.py`。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
