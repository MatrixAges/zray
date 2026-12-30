# 行为健康诊断

- **最新更新时间**：`2026-12-29 21:05`
- **当前状态**：**严重停滞纠偏（目标会话自 `14:21:56` 起已静默 `402` 分钟 / 约 `6.7` 小时：`15:05:10` 强杀挂死 `lldb` 后生成的取消通知 `f4157702` 为 `LOW` 优先级，至今仍滞留在 `messages/undelivered/` 未唤醒会话；自 `15:05` 以来连续三轮巡检零新进展；`SR-2` 与 `DX-100` 均仍待处理；严禁开新会话、严禁调 `relay_goal_session.py`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论与实证异常

1. **【严重 / `(a)` 停滞未唤醒】主会话已停摆 `402` 分钟（连续三轮巡检零新进展）**：
    - 会话 `6c62c18b` 最后活动时间仍停在 `2026-12-29 14:21:30`（`updateTime 14:21:56`），状态为空闲等待，无任何新提交、文件改动或构建进程（`HEAD b062bd3fe`）。
    - 实证原因：`15:05:10` 清理挂死 `lldb` 进程树（`task-26476`）后生成的取消消息 `f4157702-dc49-416a-a099-dd85e42a28dd.json` 优先级为 `MESSAGE_PRIORITY_LOW`，其未投递标记至今仍停留在 `.system_generated/messages/undelivered/f4157702-dc49-416a-a099-dd85e42a28dd`（`Dec 29 15:05:10`），未能唤醒会话。
    - 环境卫生与缓存：`plan-689` 的 3 个子会话（`c9250e65`、`d543086f`、`92796add`）均空闲待收口时清理；`.zig-cache` 维持约 `28.2G`（盘余 `628GiB`，根 `3.0G`、`compiler 13G`、`test 9.6G`、`cli 2.6G`）。
2. **【阻塞未解 / `(e)`】`SR-2` 仍卡 `test-rx-inference` 默认 `-Osafe` 编译期 `SEGV`**：
    - 既有结果不变：`test-state` Debug `147/147`、`test-state-runtime` `35/35`、`test-rx-inference` Debug `128/128` 通过；默认 `-Osafe` 在全新缓存下仍触发 Zig 0.17.1 编译期 `signal SEGV`（`task-26472`，`2m12s`）。
    - 源码复核确认：`packages/compiler/build.zig:134` 将 `generation_host` 的 `optimize` 设为 `if (optimize == .debug or optimize == .safe) .small else optimize`，`debug` 与 `safe` 均使用 `.small` 混编；因 `debug` 已 `128/128` 通过，排查时应在限时下二分 `SR-2` 相关改动与 `safe` 专属编译选项（勿盲猜缓存损坏或跳过测试）。
3. **【待合入 / `(e)(g)`】`SR-2` `check_call_input` 校验收窄与 `DX-100` 仍未合入**：
    - 复核 diff 确认：`packages/compiler/src/rx/root.zig:82-87` 新增 `validateSyntaxView` 与 `validateSource` 均传 `.check_call = false`，`packages/compiler/src/rx/modules.zig:190` 直传 `false`，`packages/cli/src/cli/lint/source.zig:179` 切至 `validateSyntaxView`，全局跳过 `packages/compiler/src/rx/schema/tree/validate/validate.zx:59-73` 的 `callInputTree` 缺失 `<Call in>` 检查。
    - `packages/compiler/src/rx/analysis/context/check_ref_call_safety.zx:125-128` 仍通过文件名后缀 `"::__zx_effects"` / `"::__zx_effects_tx"` 识别 effect 函数；`packages/compiler/src/rx/analysis/project/mixed.zig:299-314` 与 `check_ref_call_safety.zx:187-210` 存在双份未覆盖 `scoped ref` 扫描；`check_ref_call_safety.zx:276,280` 的两处 `copy(...)` 已由待提交的 `DX-99` 覆盖。
    - `smoke_stage1` 默认红线（墙钟 `12.0s` + 分口径历史 RSS 曲线监控）未被放宽；上轮 `w688` `11.73s`（`SR-2` 早期 `11.51s`），距 `12.0s` 仅余 `0.27–0.49s`。

## 2. 立即执行的纠偏指令（会话恢复执行时优先处理）

1. **禁止再次裸跑 `lldb` / 无超时调试命令**：后续一切构建、测试与崩溃排查必须经 `scripts/run_bounded.py --timeout <N>`（如 `60` 秒）包壳并显式传 `NotificationTimeoutSeconds`，避免再次出现死锁或取消后静默失联。
2. **定位并修复 `rx-inference-tests` `-Osafe` 编译期 `SEGV`**：在限时下二分 `SR-2` 改动（`mixed.zig`、`flow_compile.zig`、`project/flow.zig`、`program.zig`）与 `safe` 编译选项差异（核查 `generation_host` `.small` 混编仅为对照项之一），确认根因并确保 `test-rx-inference` 默认档位全绿后再提交 `SR-2`。
3. **提交 `SR-2` 前复核 `check_call_input = false` 与性能余量**：缩小 `callInputTree` 豁免范围或补负例证明未漏检；按 `plan-689.md` 跑完 `packages/compiler` 测试、`ReleaseSmall` `bootstrap-stage` + `scripts/smoke_stage1.py --profile release-small-part`（关注距 `12.0s` 余量）、`test-state`、`test-state-runtime`、`test-standard-bt9-test-tier` 与 `format:zray:check`，收口后清理已空闲的 `plan-689` 子会话。
4. **请合入 `docs/todos_self_hosted.md` 的新增 `(g)` 待办条目**（因 `docs/todos_self_hosted.md` 正有未提交改动 `DX-98`/`DX-99`，巡检未直接覆写以免冲突；另 `DX-97/98/99` 待 `SR-2/SR-3` 后统一清理）：
    - `- [ ] DX-100：收敛 RX validateTree 中全局关闭 check_call_input 的校验绕开，并将 ::__zx_effects 后缀判断与双份 scoped ref 检查收口为单一结构化来源（零新公开语法、零新增生产 Zig；归类：**已有能力的局部缺陷或未接通**）：（1）**实证根因**：packages/compiler/src/rx/root.zig:82-87（validateSyntaxView 与 validateSource 传 .check_call=false）、packages/compiler/src/rx/modules.zig:190（直传 false）与 packages/cli/src/cli/lint/source.zig:179 全局跳过 validate.zx:59-73 的 callInputTree 缺失 <Call in> 检查；packages/compiler/src/rx/analysis/context/check_ref_call_safety.zx:125-128 依赖字符串后缀 "::__zx_effects" / "::__zx_effects_tx"，且 mixed.zig:299-314 与 check_ref_call_safety.zx:187-210 重复实现未覆盖 scoped ref 扫描；（2）**第一性原理改法**：在 callInputTree 内部或校验入口精确限定豁免条件（恢复非豁免路径校验），为合成 effect 函数增加结构化标记消除后缀匹配，并将未覆盖 scoped ref 检查收敛为单一事实源；验收：缺失 <Call in> 负例、packages/compiler 与 test-state 全绿。`
