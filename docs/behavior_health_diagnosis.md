# 行为健康诊断

- **最新更新时间**：`2026-12-20 23:05`
- **当前状态**：**跑偏纠偏（子代理 `259bcca2` 执行未设超时与未排除缓存的 `grep -rnE`，在 `packages/test/.zig-cache/` `.o` 二进制上空转 55 分 33 秒导致 `11aa87e1` 再次停摆；已终止卡死进程 `30148`/`30149`）——`11aa87e1` 自 `21:02 EST` 恢复后已取得实质进展（修完 `flow.zig` 崩溃、`uses_allocator` 与最后 4 处 `BorrowingText`，达成 `ReleaseSmall` 三阶段逐字节一致 `w547-stage3`），但 `22:02 EST` 因第 4 次无界工具停摆阻塞在最后 1 条 RX 循环测试上。本会话为用户手动 `/goal` 会话，严禁开新会话、严禁调用 `relay_goal_session.py`、严禁建议切换新会话。**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 巡检事实（基于会话日志、进程、产物与源码实证）

1. **第 4 次停摆根因定位（已解除）**：
    - `22:02:28 EST` `11aa87e1` 派子代理 `259bcca2` 修改 `m5_rx_loop_scratch_test.zig` Test 1（改用 `step.rx` 调 `helper` 与 `combine`）；
    - `22:02:43 EST` `259bcca2` 调用 `rg` 报 `command not found: rg`（exit `127`），随后在 `22:02:50 EST` 退回裸跑 `grep -rnE "callThread|zx_scratch_allocator|zx_iteration_arena" packages/compiler/ packages/test/ ; ... grep -rn '<Call module=' packages/test/`，未排除 `.zig-cache`/`zig-out` 且未套 `scripts/run_bounded.py --timeout`；
    - PID `30148`（`zsh`）与 PID `30149`（`grep`）在 `packages/test/.zig-cache/tmp/aacb012010c7fb29/zxc_exec_partition_4_zcu.o` 上以 **99.6% CPU / 642 MB RSS** 持续空转 **55m33s**，已于本次巡检 `kill -TERM` 终止并确认清零。
2. **`21:02–22:02 EST` 已完成的实质进展与待确认项**：
    - `11aa87e1` 严格响应用户 `21:05` 指令（`你负责分析 交给subagent执行`），已完成：修复 `packages/compiler/src/rx/analysis/project/flow.zig` 悬垂指针/对齐问题（`readBytes`/`retainValue`）、修复 13 处 scratch 发射路径 `uses_allocator` 漏标、将最后 4 份 `genz` `BorrowingText` 文件（5 处）迁回 `copy(...)`；
    - 完成 `ReleaseSmall` 三阶段逐字节不动点：`w547-r1 == w547-r2 == w547-stage3`（SHA-256 `b33c18389329f1c16367ef333631d7eb27dd0881a2eff9da83c9b27c97302a41`，`13,736,704 B` / `13.10 MB`，`13 MB` 硬限已取消仅作记录），并重编 `packages/cli/zig-out/bin/zxc`（`26M`）；
    - `main/` 产物命中实测：`callThread(zx_iteration_arena): 138`、`zx_iteration_arena decl: 138`、`copyShallow(: 112`；**待顺手确认**：此前脚本仅扫 `main/` 子目录导致 `inline_buf`/`pub fn reset(`/ `isPlainData(` 显示为 `0`，收尾前请在共享 ABI/growth 生成文件位置确认其确实已发射且生效；
    - `test-m5-dx11` 仅余 `m5-rx-loop-scratch-tests` 1/3 失败（原因：ZX `import` 调用在链接期展开，未走运行期 `callThread`）；`w547-stage3` 尚未执行空闲隔离 `smoke_stage1.py`；`.zig-cache/verification-tmp/` 中尚留早期 `19M` 的 `w547-stage1`/`w547-stage2` 与 `w547-r1`/`w547-r2`，晋升收尾时需清理。
    - 另注：用户已于 `23:04` 明确要求**将子代理换回 Hydrogen High**；后续调用 `invoke_subagent` 须显式传入 `Model="Gemini Hydrogen (High)"`，不得再传 `Model="inherit"` 误继承主会话的 `Neon (XHigh)`。
3. **保留 `21:00` 暂存的 `DX-13` 精确增补清单（待合入 `docs/todos_self_hosted.md`）**：
    - 因 `docs/todos_self_hosted.md` 当前已有未提交变更（`DX-13`），按并发安全规则本次不改该文件，供 `11aa87e1` 在提交 `plan-547` 时一并合入：
        - **修正 `self.first == null` 评估**：`arena_runtime/declarations/methods/{alloc/grow_spans,free/inline_fast,resize/inline_fast}.zx` 均按 `inline_buf` 地址范围 `in_inline` 判定，未先判 `self.first == null` 不构成逻辑错误；真实风险集中于每实例 `1024 B` 栈上 `inline_buf` 叠加 `callThread` 循环栈帧体量。
        - **精确修正 `DX-13(2)`（`empty_*` 残留）**：全仓 `packages/{compiler,genz}/src` 的 `empty_*.concat(` 已清零（`0` 处），但 `empty_*.push(` 仍残留 **12 处 / 7 个文件**——`compiler/src/zx/modules/semantic_cache/fingerprint/library_parts.zx:169`、`compiler/src/backends/zig/fingerprint/types_bundle/external.zx:34`、`compiler/src/rx/analysis/program/linking/call/loop_rows.zx:46,98,192`、`compiler/src/rx/analysis/state_hooks/{extract_local_state.zx:100,extract_use_memo.zx:122}`、`genz/src/analysis/loop_copy/is_empty_list.zx:21`、`genz/src/analysis/store/epoch/effect_adapter_specs.zx:227-229`、`genz/src/analysis/store/request/execute/read_ref_slot_cases.zx:269`（另有 `build_listener_ast.zx:270` 的 `copy(empty_u).push(...).value.concat(...)`）。
        - **精确补充 `DX-13(1)`（重复图遍历）**：`packages/genz/src/analysis` 下共 **44 个文件**存在 `.kinds.map(`（其中 `types.kinds.map(` **17 个文件**），含 `plan-547` 新增的 `copy_shallow_loop.zx:173`、`copy_shallow_check.zx:106` 与 `placement_opaque_input.zx:61`，后续须复用 `packages/genz/src/analysis/types/reachability/children.zx` 收敛。
        - **精确修正 `DX-13(3)`（AST 样板体量）**：`packages/genz/src/analysis/**/*.zx` 实测 **297,886L**、`arena_runtime/` **5,808L**（三份 `inline_fast.zx` 合计 **739L**）、`growth/declarations/` **8,811L**（`is_plain_data.zx` 302L + `is_plain_fields.zx` 287L），`plan-547` 16 份新增 `.zx` 共 **3,946L**。须严守零 `RawCode`/零模板红线，优先抽取共享 `inline_range` 结构化辅助并评估高层组合原语。
        - **增补 `DX-13(4)`（工具防停摆约束）**：本机未安装 `rg`，禁止在任何子代理提示词或命令中退回裸跑 `grep -rn`，所有源码检索必须限定 `src/` 并排除 `.zig-cache`/`zig-out`/`.git` 且套 `run_bounded.py --timeout 20`（`lldb`/`gdb`/`debugserver`/`sample` 已被 `run_bounded.py` 硬拦截）。

## 2. 对目标会话（`11aa87e1-3710-49b5-ba56-3bbfc5b59495`）的明确纠偏指令

1. **立即杜绝 `grep` 扫缓存停摆（派发每个子代理时明文写入约束）**：本机无 `rg`；所有检索一律限定 `src/` 子目录并加 `--exclude-dir=.zig-cache --exclude-dir=zig-out --exclude-dir=.git --include='*.zx' --include='*.rx' --include='*.zig'`，且经 `python3 scripts/run_bounded.py --timeout 20 -- ...` 启动，严禁裸跑 `grep -rn` 或 `lldb`。
2. **收尾 `plan-547` 最后几步**：检查并清理 `259bcca2` 后，继续按“主控分析、子代理改代码”完成 `m5_rx_loop_scratch_test.zig` Test 1（`step.rx` 调 `helper`/`combine`）；串行跑通 `test-m5-dx11`、编译器单元测试与 `doc_examples_drift_test.ts`；在共享 ABI/growth 生成目录确认 `inline_buf`/`reset`/`isPlainData` 已实际发射；空闲隔离跑通 `smoke_stage1.py --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0`（对象为 `w547-stage3`），并清理旧 `19M` `w547-stage1/2` 与 `w547-r1/r2`。
3. **子代理模型切换为 `Gemini Hydrogen (High)`**：响应用户 `23:04` 新要求，接下来所有 `invoke_subagent` 调用一律显式传 `Model="Gemini Hydrogen (High)"`（`/swarm` 模式同步切回 `hydrogen high`）。
4. **继续在本手动 `/goal` 会话内推进并在提交前合入 `DX-13` 精确增补**：严禁调用 `relay_goal_session.py` 或新开会话；勿在当前 `plan-547` 扩面做 `DX-13` 重构，仅更新 `docs/todos_self_hosted.md` 条目数字与防停摆条款。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确指引/纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
