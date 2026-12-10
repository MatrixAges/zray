# 行为健康诊断

- **最新更新时间**：`2026-12-09 18:22`
- **当前状态**：**Waves 217–227 主线进度健康（P0 生命周期 Step A 持续净收敛），但当前 Wave 228 存在即时阻塞卡滞与 `zxc lint` / 240 行红线违规需纠偏（(a)/(d)/(f)）**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal` + `Gemini 4 Neon (High)`；最近一次用户指令 `2026-12-09T11:19:12-05:00` / `11:16:15-05:00` 明确要求优先推进 `docs/todos_self_hosted.md` P0 严格无标注生命周期模型 Step A -> Step B；手工 `/goal` 会话免除 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前自最近一次用户指令后已推进约 423 分钟并完成 11 个干净波次，目前因后台 `task-42295` 处于 `RUN_STATE_IDLE` 等待态）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的既得成果（健康，务必保留）**：
    - **Wave 211 Track B 430 MB RSS 退化已完全解除，Waves 217–227 持续高质量落地**：自用户 `11:16`/`11:19` 指示切入 P0 生命周期专项后，已完成 **11 个干净提交**（最新 `8c461c533` 收口机制 1 并落地机制 3 Pilot 3a），`w227-stage2` 实测 `10.89 MB`（`11,420,752 B`）、`smoke_stage1.py` **`6.52s / 249 MB`**、冷 `main.json` **`6.23–6.26s / 252.5–260.9 MiB`**、冷 `execution.json` **`7.60s / 335.9 MiB`**、冷 `calc.zx` `B1`（`--no-cache`）**`1.30s / 309.7 MiB / 166,248 B`**，`test-ownership-contracts` 已从空跑恢复为 **`100/100` PASS**（`test-loan-lifetime-prototype` `10/10` Zig + `6/6` Node 全绿）。
    - **环境卫生达标**：当前无多余 `git worktree`、无 `zxc-bootstrap --serve` 残留、无孤儿 `zig` 构建进程、无未清理的闲置 Swarm worker（`0` 个非空闲子会话），`check_repo_rules.py --base HEAD --check-serve` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve` 均通过。
    - **Wave 228 初步不动点已成立**：未提交的 `ZxArena`（`arena_runtime/`）试点已通过 `w228-stage1/2/3` 编译验证，`sha256(w228-stage2) == sha256(w228-stage3) == 363e75115a7c6ec5e8e1b00dd7a116ed79df84271bc0cd0db647960bc5c993e1`，`w228-stage2` `smoke_stage1.py` 为 `6.48s / 258 MB / 10.89 MB`（`STAGE1_SMOKE=PASS`）。
2. **(a) 未排除 `.zig-cache` 的 `grep -rn` 导致活跃会话即时阻塞卡滞**：
    - `#42295`（`18:14:34-05:00`）启动 `grep -rn "ownership-contracts" packages/test/`，既未排除 `.zig-cache/` 也未接入 `scripts/run_bounded.py` 或设置超时保护；由于 `packages/test/.zig-cache/z/` 现积压 **`1,316,126`** 个缓存条目（外加 `o/` `19,741` 个目录），`pid 76994/76995` 已空耗 **`7m56s+`**（CPU `4m28s+`）扫描缓存目录并导致主会话持续 `RUN_STATE_IDLE` 挂等（对比 `grep -rn --exclude-dir=.zig-cache` `<0.1s` 即可返回），且 1 分钟前 `#42266` 刚因同类 `.zig-cache/o` `grep` 被取消后再次踩坑。
3. **(d)/(f) Wave 228 新增 `packages/genz/src/analysis/arena_runtime/` 未跑 `zxc lint` 且 5 个文件严重突破 `240` 行红线**：
    - 监控实测 `env ZXC_RESIDENT_GENERATOR=0 ./packages/cli/zig-out/bin/zxc lint packages/genz/src/analysis/arena_runtime` 退出码 `1`，存在 **6 项失败**：
        - [build.rx](../packages/genz/src/analysis/arena_runtime/declarations/build.rx)：`import order, blank lines or indentation require formatting`；
        - [resize.zx](../packages/genz/src/analysis/arena_runtime/declarations/methods/resize.zx)：**`790` 行**（超 `240` 行上限 `3.3x`）；
        - [alloc_grow.zx](../packages/genz/src/analysis/arena_runtime/declarations/methods/alloc_grow.zx)：**`575` 行**（超 `240` 行上限 `2.4x`）；
        - [lifecycle.zx](../packages/genz/src/analysis/arena_runtime/declarations/methods/lifecycle.zx)：**`460` 行**（超 `240` 行上限 `1.9x`）；
        - [alloc_search.zx](../packages/genz/src/analysis/arena_runtime/declarations/methods/alloc_search.zx)：**`336` 行**（超 `240` 行上限）；
        - [free.zx](../packages/genz/src/analysis/arena_runtime/declarations/methods/free.zx)：**`335` 行**（超 `240` 行上限）。
    - 对照同仓标杆 [map_runtime/declarations/](../packages/genz/src/analysis/map_runtime/declarations/)（**0 个文件超 `240` 行**），`arena_runtime/` 仅对其中的 `methods/*.zx` 跑了 `zxc fmt --write`，遗漏了 `build.rx` 与全目录 `zxc lint` 验收。
4. **(b)/(d) Wave 228 `ZxArena` 冷态 RSS / `calc.zx` 实测尚待补齐，禁止先扩面**：
    - `w228-stage2` 当前仅跑了 `smoke_stage1.py`（`258 MB` 较 `w227-stage2` `249 MB` 暂升 `+9 MB`，`__TEXT +14.5 KB`），尚未完成冷 `/usr/bin/time -l` `main.json` / `execution.json` / `calc.zx B1` 对比与 `test-ownership-contracts` 新增防泄漏单测实跑。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **严禁对未排除 `.zig-cache` 的包目录运行裸 `grep`/`find`/`du`**：
    - 在仓库或 `packages/*` 内检索代码必须使用 `git grep` 或显式加 `--exclude-dir=.zig-cache --exclude-dir=.zxc --exclude-dir=zig-out --exclude-dir=.git`（对大范围检索或脚本批处理统一使用 `scripts/run_bounded.py --timeout <N>` 与 `NotificationTimeoutSeconds` 保护），彻底杜绝在 `.zig-cache/z` 百万级缓存文件上挂等。
2. **合入 Wave 228 前按职责拆分 `arena_runtime/` 并通过 `zxc lint` 全绿门禁**：
    - 参照 `packages/genz/src/analysis/map_runtime/declarations/` 的分形组织，将 `resize.zx`（790L）、`alloc_grow.zx`（575L）、`lifecycle.zx`（460L）、`alloc_search.zx`（336L）、`free.zx`（335L）按方法与逻辑步骤拆分为全部 **`<= 240` 行**的内聚模块（不要用 `--max-lines` 绕过），并运行 `zxc fmt --write packages/genz/src/analysis/arena_runtime/` 与 `zxc lint packages/genz/src/analysis/arena_runtime/` 确认 **0 错误**。
3. **严格执行“先小切片实测冷 RSS/耗时净结果再扩面”**：
    - 拆分后重编 `w228-stage1/2/3`（保持 `stage2 == stage3` 按位一致与 `smoke_stage1.py` 默认红线 PASS），实测冷 `/usr/bin/time -l` `main.json`、`execution.json`、`calc.zx B1 (--no-cache)` 端到端冷 `zray -> bin` 指标以及 `test-ownership-contracts`（含新增 `non-store loop ZxArena does not leak chunks into bump parent arena`）与 Tier 1 回归。
    - 确认 `ZxArena` 本身无 RSS/wall 退化并收口提交本切片后，再于下一切片或确认负 RSS 收益后再推进内联 `.map`/`.filter`/`ListOperation.Push`/`Template` 循环 scratch 路由。
4. **收口时按规范清理膨胀测试缓存**：
    - Wave 228 收口且无活跃构建时，按 [清理 Skill](../skills/build-artifact-cleanup/SKILL.md) 运行 `python3 scripts/clean_build_artifacts.py --apply`（保留 `.zig-cache/.cleanup-keep` 登记的固定引导器），清理 `packages/test/.zig-cache/`（现 `1.31M+` 条目）与过期验证产物。
    - 继续保持手工 `/goal` 会话推进（不要调用 `relay_goal_session.py`），本波提交推送时务必一并包含已更新的 [AGENTS.md](../AGENTS.md) 与本诊断文档。

## 3. 使用说明

- **监控员触发提醒**：每小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
