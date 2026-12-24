# 行为健康诊断

- **最新更新时间**：`2026-12-23 19:05`
- **当前状态**：**健康（上轮 `17:05` 纠偏已全部落实；检出 `DX-41` 轻量防碎拆改进项，勿重开会话、勿打断在途 `BT-11b`）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 上轮纠偏执行与近两小时成果复核

- **`17:05` 纠偏已完整落实并连续推进三项里程碑**：
    - `6df005d91`（`17:22`，`DX-39`）：撤回 `basis.zig (+480)` 并行试点，以 `PROD_ZIG=+0/-0` 过 `--diagnosis-gate`；`standard-bitset` Debug fuzz 改以 `ReleaseSafe` 编译，`test-standard-resources` 维持 `6m10s`；`smoke_stage1` 压回 `11.56–11.59s / 406–408MB`。
    - `75b8e25f9`（`18:04`，`DX-40`）：`genz` 静态常量只读数组零分配提升（17,813 份产物常量 `.dupe` 由 632 清零至 **0**），并在 `uniqueness/flow/solve/` 以纯 RX/ZX `.parallelMap` SCC 分层求解替代 30 个旧串行/冗余文件（`basis.zig` 零修改，`PROD_ZIG=+0/-0`），`smoke_stage1` 降至 **`11.23–11.26s / 458–463MB / 14.38MB`**（`-0.33s`）。
    - `af21583b6`（`18:33`，`BT-11a`）：`semantic_cache`（`zxc.module.v9`）与 `backends/zig/fingerprint` 完成 `interface_digest` / `body_digest` 双指纹分离，`smoke_stage1` 维持 **`11.21–11.36s / 442–466MB / 14.41MB`**（距 `12.0s` 余 `0.64–0.79s`）。
- **纪律核查正常**：`10:16`「关闭codex委托者」持续生效；本周期 10 次子代理派发全部使用 `Gemini Hydrogen (High)` `Workspace="inherit"` 且已全部清理（100 个子会话零非空闲）；零额外 worktree、零孤儿 `--serve` / 失控进程，在途 `test-std-bundle` 正常运行中。

## 2. 本轮实证观测与轻量改进项（已写入 `DX-41`，不阻断当前收口）

1. **`(d)/(g)` `--wave-gate` 缺 `--cohesive-host` 再次诱发 `<= 48L` 碎拆（`DX-37` 复发）**：
    - `skills/codex-executor/scripts/audit_wave.py:88,193-197,243-248` 仅在 `--diagnosis-gate` 下启用 `--cohesive-host`（上限 `200L`），导致在途 `plan-595.md:12,16,30` 在规划阶段就要求所有新增 `std_bundle` Zig 文件 `<= 48L`，将本可内聚的两个薄宿主模块拆为 6 个 23–47L 文件（`cli/src/cli/std_bundle/{root(47L),attach(40L),locate(23L)}.zig`、`compiler/src/zx/modules/project/std_bundle/{root(44L),sources(45L),exports(43L)}.zig`）。
    - 同时 `cli/src/cli/std_bundle/root.zig:33-42` 的 `ensureLoaded` 用 `std.mem.indexOf(u8, src.source, "std:")` 做朴素子串匹配，注释/字符串含 `"std:"` 会误加载 `std.zxcir`。
2. **`(b)` `smoke_stage1` 峰值 RSS 随 `.parallelMap` 小幅上抬（趋势观测，未越线）**：
    - `406–408MB`（`DX-39`）→ `458–463MB`（`DX-40`）→ `442–466MB`（`BT-11a`），相对 `DX-39` 上抬约 `+13%`（主因纯 `.parallelMap` 多线程层分配，已归入 `BT-24` 持久池/每线程回收，距 `1200MB` 红线仍有充足余量）。
3. **在途提交前提醒**：`audit_wave.py --base HEAD --wave-gate` 当前仅报 `packages/compiler/src/zx/modules/standard_sources/expand.zx` 待格式化（常规在途状态），提交前照常执行格式化即可。

## 3. 后续建议（勿拆改在途 `plan-595`）

1. **继续按计划完成当前 `BT-11b`（`plan-595`）验证、格式化 `expand.zx`、隔离冷构建基准对比与提交**，无需返工重排已可运行的 6 个 `std_bundle` 小文件。
2. **巡检员已将 `DX-41` 直接写入 `docs/todos_self_hosted.md`**（检查时该文件无本地修改）；后续推进到工具链/清理项时按 `DX-41` 补齐 `--wave-gate --cohesive-host` 并收紧 `ensureLoaded` 检测，避免后续任务再硬拆 `<= 48L` 碎片。
3. **维持 `smoke_stage1.py` `1200MB / 12.0s` 硬门限不动**，在 `BT-24` 落地时一并核查 `smoke_stage1` RSS 回落情况。

## 4. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
