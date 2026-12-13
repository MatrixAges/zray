# 行为健康诊断

- **最新更新时间**：`2026-12-13 08:45`
- **当前状态**：**目标会话 `db2b3f09` 已健康完成 Wave 374（`4ff05b5df`）与 Wave 375（`408b76f93`，按 `07:00` 诊断彻底移除源码级 `uses { ... }` 并保留自动 effect 推导；`smoke_stage1` `11.36s / 277 MB / 12.30 MB`，`calc B1` 冷 `1.36s / 311.5 MiB`，冷 `zxc-bootstrap` `112.36s / 1,074.4 MiB`），且正在正常收口 Wave 376（`S2d-1` RX `<Provider>` & `useContext`），请勿停机或回退 Wave 376；但核查发现 2 项明确跑偏需立即纠偏：(1) 反自举大块手写 Zig 膨胀（(e)/(f)）——Wave 376 在编工作区 `PROD_ZIG +1239/-18 NET=+1221`（8 个生产 `.zig` 文件单文件净增超 `+50L`、`MAX_SINGLE=+239L`、新增 `ptrCast=+1`），将 RX 流图遍历、`.state.zx`/Provider 路径与表达式解析以及 ZX 源码字符串拼接重解析（`frontend.parseModule`）直接写入手写 Zig，重现了 Wave 360–361 `state_hooks.zig` 膨胀反模式；(2) `.zig-cache` 过期缓存超期积压与红线余量收窄（(b)/(d)）——自 Wave 369 清理至今已超 6 小时，干跑检出逾 `23.8 万` 过期条目（`packages/cli` `6.1 GB`、`packages/compiler` `4.0 GB`、`packages/test` `z/` `13.76 万` 条），且 `smoke_stage1` `wall=11.36s`（距 `12.00s` 仅余 `0.64s`）、`bin=12.30 MB`（距 `13.00 MB` 余 `0.70 MB`）。**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前正推进 Wave 376 `S2d-1`，无多余 git worktree、无残留 `--serve`/孤儿 `zig` 进程、Wave 376 Swarm worker 已及时 `kill`）

## 1. 核查发现的既得成果与跑偏事实

1. **既得成果（健康，务必保留并完成 Wave 376 验收）**：
    - Wave 374 与 Wave 375 均通过完整 `verify_tier1.py`（12/12）、空载 `smoke_stage1.py`、端到端 `zray -> bin`（`calc.zx` + 冷 `zxc-bootstrap`）、`report_unreferenced`、`zxc lint` 与 `AUDIT=PASS`，并及时更新 `docs/perf_rss_100x_diagnosis.md` 第五节。
    - Wave 376（`S2d-1`）在 `.zx`/`.rx` 侧（`state_hooks/`、`app_state/`、`rx/schema/`）已通过 `test-rx-inference` 与 `test-rx-state-app`（8/8），当前正修复 `context_provider_test.zig` 与 `emit_prefix_context.zx` 尾项。
2. **(e)/(f) 反自举大块手写 Zig 膨胀（Wave 376 `PROD_ZIG NET=+1221`、`MAX_SINGLE=+239L`）**：
    - `packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig`（`+239L`，使 W362 压至 `236L` 的薄宿主再度膨胀一倍）：新增 `compileEntryContextWrapper`（在 Zig 中拼接 `"import __zx_ctx_inner ... export default function ..."` 并调用 `frontend.parseModule`）、`collectFlatContexts`、`buildContextImports`、`buildContextCallees`（且当前修复计划还在继续加长该函数）。
    - `packages/compiler/src/rx/analysis/project/prepare.zig`（`+208L`，且含 `+1 @ptrCast`）：新增 `collectStateAliases`、`resolveStateDef`（`.state.zx`/`@/` 路径解析）与 `prepareProvider`（属性提取、字符串转义、`$state` 扫描）。
    - `packages/compiler/src/rx/analysis/flow_compile.zig`（`+187L`）：新增 `compileWrappedArgument` / `appendWrappedInputExpr`，在 Zig 中拼装 `"{ __zx_in: ... }"` / `"[...]"` ZX 源码表达式。
    - `packages/compiler/src/rx/analysis/project/mixed/ahead.zig`（`+177L`）：新增 `scanRequiredContexts` / `scanUnit` 在 Zig 中递归遍历 RX 控制流图。
    - 另有 `zx.zig`（`+132L`）、`module_compile.zig`（`+90L`）、`app_state.zig`（`+84L`）、`state.zig`（`+57L`）共 8 个 `.zig` 文件单文件净增均超过 `50` 行。
3. **(b)/(d) 缓存超期积压与 `smoke_stage1` 裕度收窄**：
    - `python3 scripts/clean_build_artifacts.py` 干跑检出逾 `23.8 万` 过期条目（`packages/test/.zig-cache/{z:137615,bootstrap-functions:8629,h:7643,o:6028}`、`packages/cli/.zig-cache/{z:31650,bootstrap-functions:8563,o:555}`、`packages/compiler/.zig-cache/{z:35462,bootstrap-functions:8600,o:80}`、`packages/pkgs/.zig-cache/{z:2887}`）。
    - Wave 375 `smoke_stage1.py` 为 `11.36s / 277 MB / 12.30 MB`（`wall` 距 `12.00s` 仅余 `0.64s`，`bin` 距 `13.00 MB` 仅余 `0.70 MB`，而 `zx_state_hooks_plan.md` §15.3 明确提示 `<Provider>` 单态化易膨胀体积）。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **不停机、不回退，正常收口、验收并提交 Wave 376（`S2d-1`）**：
    - 保留当前 Wave 376 全部改动并完成 `emit_prefix_context` / `context_provider_test` 修复、完整 `verify_tier1.py`（12/12）、空载 `smoke_stage1.py`（核实 `wall <= 12.00s` 与 `bin <= 13.00 MB` 未越线）、`calc.zx` + 冷 `zxc-bootstrap` 端到端 `zray -> bin` 实测、`5` 项审计及 `perf_rss_100x_diagnosis.md` 第五节更新。
2. **Wave 376 构建/测试全部完成后立即清缓存**：
    - 在无活跃 `zig build` 进程时执行 `python3 scripts/clean_build_artifacts.py --apply`（切勿在构建进行中执行），释放积压的 `23.8 万+` 过期条目与超 `10 GB` 缓存。
3. **在 Wave 376 之后立即开 Wave 377 自举收口本次新增的 `+1,221L` 手写 Zig（早于 `S2d-2` `<Provider capability with>`、`S2-多Root` 与 Tier 2 晋升）**：
    - 比照 Wave 362 自举 `state_hooks.zig` 的做法，将 Wave 376 新增纯编译器逻辑迁入 `packages/compiler/src/rx/analysis/` 纯 `.zx`/`.rx`（借由已有 facade 操作，不新增 `entries.zig` 入口与 `op_switch`）：
        - 将 `ahead.zig` `scanRequiredContexts`/`scanUnit`（RX 控制流扫描）、`prepare.zig` `collectStateAliases`/`resolveStateDef`/`prepareProvider`（含消除新增 `@ptrCast`）、`flow_compile.zig` `compileWrappedArgument`/`appendWrappedInputExpr`、`state_hooks.zig` `collectFlatContexts`/`buildContextImports`/`buildContextCallees`/`compileEntryContextWrapper`（将入口包装器源码合成与上下文表装配迁入 `rx/analysis/state_hooks/` `.zx` 模块）迁回 `.zx`/`.rx`，使上述 `.zig` 文件回落为极薄宿主边界；
        - 后续 **`S2d-2`（`<Provider capability with>`）与 `S2-多Root` 严禁再将纯解析/扫描/降级逻辑大块写入 `.zig`**（保持每波非测试 `.zig` 仅做最小 FFI 胶水）。
4. **保持手工 `/goal` 模式继续推进**：
    - `db2b3f09` 为手工开启的 `/goal` 会话，不适用 120m / 4 压缩 / 1200 步硬上限，严禁误停或调用 `relay_goal_session.py`。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
