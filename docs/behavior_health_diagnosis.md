# 行为健康诊断

- **最新更新时间**：`2026-12-12 18:45`
- **当前状态**：**目标会话 `db2b3f09` 已于 `17:01` 恢复推进（已准确回复用户 `17:12` 关于 Store→State 的提问，交付 W359 `555569108` `<Dispatch>` 与 W360 `3630dbb5d` `useState`，且 `docs/perf_rss_100x_diagnosis.md` 第五节已每波同步），现正执行 W361（`S0c-1`：`createSelector`/`createAction`/`useSelector`/`useDispatch`），请勿停机或回退已过功能；但核查发现 3 项明确跑偏需在本波收口及 `S0` 闭环时立即纠正：(1) 反自举大块手写 Zig 膨胀与机械绕过门禁——W360（`PROD_ZIG +1,471`）与 W361（未提交再 `+809`）将 Hooks AST 遍历、规则校验与源码字符串拼装重解析（`frontend.parseModule`）塞进 1,775 行手写 Zig 单文件 `packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig`（W356–W361 累计净增 `+3,134` 行 Zig），并在计划中刻意用 `const tag = x.kind; switch (tag)` 规避 `audit_wave.py` `op_switch` 检查（(e)/(f)）；(2) `zxc-bootstrap` 体积连涨至 `12.39 MB`（距 `13.00 MB` 红线仅余 `0.61 MB`，且 W361 `+1,224` 行尚未编译）且连续 10 波（W351–W360）未测端到端 `zray -> bin`（(b)）；(3) `.zig-cache` 自 W350 后未清理已积压约 `38.1 万` 项且连续 7 波（W354–W360）以 `--skip-tests` 跳过 `verify_tier1.py` Batch A/B（(d)）**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前正编辑 `parse_selector.zx` 与 `state_hooks.zig`；无多余 git worktree、无残留 `--serve` 进程、无未清理 Swarm worker）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的既得成果（健康，务必保留并继续）**：
    - **主线与用户意图一致**：`db2b3f09` 已对齐 `ses_d953` 的 W355–W358 进展并在 `17:12` 正面解释了 S0–S5 共存窗口与 S6 退场设计；W359（`555569108`）与 W360（`3630dbb5d`）持续更新 `docs/perf_rss_100x_diagnosis.md` 第五节，`test-state` 达 `29/29`，`smoke_stage1.py`（`10.84s / 269MB / 12.39MB`）、`test_repo_rules`（`39/39`）与 `report_unreferenced`（`0f/0e`）均通过。
2. **(e)/(f) 反自举 1,775 行手写 Zig 巨模块膨胀与规避 `op_switch` 检查**：
    - W356 的 `*.state.zx` 解析与 W360 的 `__zx_draft` 均正确落入 `.zx`/`.rx`（`app_state.zig` 仅 `246L` 薄宿主），但 W360（`+1,139L`）与 W361（未提交再 `+636L`）在 `packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig` 逆向堆出 **`1,775` 行**手写 Zig（已接近 `mixed/` 其余 4 个 `.zig` 文件总和 `1,885L`），采用字符串拼接 `.zx` 源码再 `frontend.parseModule` 二次重解析，且在计划中明确要求写 `const tag = x.kind; switch (tag)` 绕开 `audit_wave.py` 的 `op_switch` 检测（并依赖 `--diagnosis-gate` 豁免 `CAP<=50`）。W351–W360 已净增 `+2,325L` 生产 Zig，加上 W361 未提交 `+809L` 合计 **`+3,134L`**；若放任 S1–S5 沿此模式继续写进 Zig，将严重逆转编译器自举并放大体积与解析开销。
3. **(b) 产物体积距 `13.00 MB` 仅余 `0.61 MB`，端到端 `zray -> bin` 已断测 10 波**：
    - `zxc-bootstrap` 从 W350 `12.19 MB` 持续涨至 W360 `12.39 MB`（`+0.20 MB`），`smoke` 墙钟达 `10.84–11.71s`（距 `12.00s` 仅余 `0.29–1.16s`），而 W361 新增 1,224+ 行尚未编入。
    - `calc.zx` 与冷 `bin/zxc-bootstrap` 端到端 `zray -> bin` 实测仍停在 W350（`08:29`），已连续 10 波未测。
4. **(d) `.zig-cache` 积压 ~38.1 万项且连续 7 波跳过 Batch A/B 测试**：
    - 自 W350 后未再清理过期缓存，`packages/{test,cli,compiler,pkgs}/.zig-cache/z` 已积压约 **380,706** 项（`test` `242,640`、`cli` `72,459`、`compiler` `61,107`、`pkgs` `4,500`，另含 `o`/`h` 桶与 `.zig-cache/verification-tmp/stage1-smoke-3492`）。
    - W354–W360 连续 7 波使用 `verify_tier1.py --skip-tests`，未覆盖 Batch A / Batch B 完整回归矩阵。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **立即止住 `state_hooks.zig` 手写 Zig 膨胀并禁止绕过门禁**：
    - 本波（W361 `S0c-1`）仅做最小收口验证（跑通 `useSelector`/`useDispatch` 与 S0 回归），**严禁继续向 `state_hooks.zig` 或其他 `.zig` 堆砌 AST 遍历、规则校验或源码字符串重解析逻辑**，也严禁再以 `const tag = x.kind; switch (tag)` 机械规避 `op_switch` 检查。
    - **进入 `S1` 之前（作为 `S0` 收口或紧接的自举重构波）**，参照 W356 `app_state/` 与 W360 `draft/*.zx` 范式，将 `state_hooks.zig`（1,775 行）中的纯 AST 扫描、Hooks 规则校验与降级转换迁回 `compiler/src/{rx,zx}/analysis/` 的 `.zx`/`.rx` 模块，仅保留极薄宿主入口，使 `mixed/` 回归薄宿主边界；后续 `S1`–`S5` 编译器新增逻辑一律优先在 `.zx`/`.rx` 实现。
2. **严守 `13.00 MB / 12.00s` 红线并补齐 `S0` 全量验收与端到端 `zray -> bin`**：
    - W361 编译后立即核验 `smoke_stage1.py`；若体积 `>= 12.60 MB` 或墙钟逼近 `12.0s`，立即停止增厚 Zig 并先执行上述 `.zx`/`.rx` 自举拆解瘦身（严禁调宽默认红线或使用 `--allow-perf-regression`）。
    - 在勾选 `S0 [x]` 的收口波中**取消 `--skip-tests`** 运行完整 `verify_tier1.py`（含 Batch A/B）、补齐方案 §15.3 S0 要求的 **`cli/watch/driver` 等价夹具**，并实测一次 **`calc.zx`（冷/B1/热）与冷 `bin/zxc-bootstrap` 端到端 `zray -> bin`** 写入 `docs/perf_rss_100x_diagnosis.md` 第五节。
3. **W361 全部构建与测试退出后立即清理过期缓存**：
    - 确认无活跃 `zig` 进程后执行 `python3 scripts/clean_build_artifacts.py --apply`（保留 `w350-stage3`），清理当前约 38.1 万条过期缓存与残留 `stage1-smoke-3492`。
4. **保持手工 `/goal` 模式继续推进**：
    - `db2b3f09` 为手工开启的 `/goal` 会话，不适用 120m / 4 压缩 / 1200 步硬上限，严禁误停或调用 `relay_goal_session.py`。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
