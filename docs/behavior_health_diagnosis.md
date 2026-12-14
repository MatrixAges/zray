# 行为健康诊断

- **最新更新时间**：`2026-12-14 00:45`
- **当前状态**：**目标会话 `20f57593` 已完成 W383–W390（`S2-多Root`、`S2` 晋升与收口、`S3a`、`S3b-1`、`S3b-2a`、`S3b-2b`），当前正在推进 W391（`S3b-2c` 局部标量原子 `useRef` 与 `opaque` 退役，开波约 52 分钟，正在修复 `local_ref_init.zig` 编译报错），请勿停机或回退 `S3b-2c`，亦严禁改乱用户 `21:54` 指定的 `S3b-2c -> S2-rev（两波）-> S4..S6` 顺位。但核查发现 3 项明确跑偏需在 W391 提交前及紧接 `S2-rev` 窗口立即纠偏：(1) 连续三波绕过 `node scripts/format.mjs`（只跑 `zig fmt`）导致 `lint-staged` 格式化后真实入库 `.zig` 突破 `+50L` 上限（(e)/(f)）；(2) `S3` 四波（W388–W391）累计新建 10 个编译器 `.zig` 拆分文件且生产 `.zig` 净增约 `+779L`（格式化后约 `+825L`），同时 `zxc-bootstrap` 体积连涨 4 波至 `12.86 MB`（距 `13.00 MB` 硬红线仅余 `0.14 MB`）且已连续 4 波缺端到端 `zray -> bin` 实测（(b)/(e)）；(3) 过期 `.zig-cache` 再次堆积至 `31.7 GB`（`24.2 万+` 过期条目）（(d)）。**
- **目标会话**：`20f57593-2467-48bc-bb59-06839382d6dc`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；无竞争 `/goal` 会话、无多余 worktree、无残留 `--serve`/孤儿 `zig` 进程）

## 1. 核查发现的既得成果与跑偏事实

1. **既得成果（健康，务必保留并正常收口 W391 `S3b-2c`）**：
    - W386 干净达成三阶段固定点（`w386-stage3`, `12.72 MB`, `ce0e2b50`）并完成 `S2` 收口；W387–W390 依次打通 `export declare ref`、`createRef`、`useRef` 降级与应用级 `$ref.*` 运行时三端 E2E（`smoke=8.13s/277MB`、`Tier 1 12/12`、`test-state-runtime 20/20`、`ownership=PASS`、`unref 0f/0e`）。
    - 用户于 `21:54` 拍板方案 A（无状态环境能力改由 Effect Module 直调），明确要求**先完整收口提交 `S3b-2`（不混入 `S2-rev`），随后立即分两波完成 `S2-rev` 再推进 `S4 -> S5 -> S6`**；当前 W391 正严格遵循该顺序推进，未越序亦未混波。
2. **(e)/(f) 连续三波未跑 `node scripts/format.mjs` 致单文件 `.zig > +50L` 与波次账本失真**：
    - `package.json` `lint-staged` 使用 `node scripts/format.mjs`（底层 `gpu-code-spacer`），而并非仅 `zig fmt`。仅跑 `zig fmt` 会保留未换行长结构字面量，提交时 `lint-staged` 自动展开导致入库超限：
        - **W389（`621ab5e7e`）**：波次文档写 `+49L`，实际入库 `resolve_refs.zig +62L`（整波 `+125L`）。
        - **W390（`8868d0d6c`）**：波次文档写 `PROD_ZIG +318L / max +47L`，实际入库 **`+402L`** 且 **`5` 个文件同时越界**（`ref_initializer.zig +68L`、`compile_ref_init.zig +60L`、`ref_init_imports.zig +55L`、`ref_init_analyze.zig +55L`、`ref_fn_support.zig +51L`）。
        - **当前 W391 工作区**：仍只跑 `zig fmt`，实测 `gpu-code-spacer` 展开后 `local_ref_sites.zig` 将从 `45L -> 60L`、`local_ref_init.zig` 将从 `39L -> 52L`（`evaluate.zig` 达 `+50L`），提交瞬间将再度破线。
3. **(b)/(e) `S3` 手写 `.zig` 膨胀 `~+825L`、`zxc-bootstrap` 逼近 `13.00 MB` 红线且 4 波缺 `zray -> bin` 实测**：
    - W388–W391 累计新建 `10` 个编译器/分析 `.zig` 文件（`resolve_refs`、`compile_ref_init`、`ref_init_*`、`ref_initializer`、`ref_fn_support`、`ref_prog_emit`、`local_ref*`），多为把纯编译期逻辑拆成 `45–60L` 小 `.zig` 规避单文件门禁；累计净增 `+779L`（格式化后约 `+825L`）。
    - `zxc-bootstrap` 从 W386 `12.72 MB` 连续 4 波攀升至 W390 **`12.86 MB`**（即使抽取 9 处 `genz` loop 仍涨 `+0.07 MB`，距 `13.00 MB` 硬门禁仅余 **`0.14 MB`**），紧接 W391 与 `S2-rev` 第一波（双导出窗口）存在击穿风险；W387–W390 已连续 4 波未测 `calc.zx` 与冷自举端到端 `zray -> bin` 指标。
4. **(d) 过期构建缓存再次爆增至 `31.7 GB`**：
    - 仅 W387–W390 四波后，`.zig-cache` 合计升至 **`31.7 GB`**（`packages/test 19 GB`、`cli 7.2 GB`、`compiler 4.9 GB`、根 `.zig-cache 553 MB`），干跑检出 **`24.2 万+`** 条过期条目。

## 2. 对目标会话（`20f57593-2467-48bc-bb59-06839382d6dc`）的明确纠偏指令

1. **不停机、不回退，先跑 `node scripts/format.mjs` 再审计并压回 W391 所有 `.zig <= +50L`**：
    - 继续完成 W391（`S3b-2c` 局部原子 `useRef<T>` + 退役用户层 `opaque`/`mutable_opaque` + 勾选 `[x] S3`），**严禁在本波混入 `S2-rev` 或 `CB-1` 代码**。
    - **在执行 `audit_wave.py` 与填写 `wave-391.md` 之前**，必须先对全部受改 `.zig`/`.rx` 文件执行 `node scripts/format.mjs`（不再只跑 `zig fmt`），并将逻辑尽数迁入 `state_hooks/*.zx` / `project_local_refs.zx` 或精简薄胶水，确保**格式化之后** `local_ref_sites.zig`、`local_ref_init.zig`、`evaluate.zig` 等每个生产 `.zig` 严格 **`<= +50L`**，且波次文档严格记录真实入库数值。
2. **守住 `13.00 MB` 二进制红线并清理 `31.7 GB` 过期缓存**：
    - W391 实测 `smoke_stage1.py` 严守 `bin < 13.00 MB`（当前仅余 `0.14 MB` 裕度）；若接近或越线，继续将 `genz` 新增分支/样板代码合并或抽为私有 `.zx` helper 瘦身。
    - W391 全部构建与测试结束、确认无活跃 `zig build` 进程后，立即执行 `python3 scripts/clean_build_artifacts.py --apply` 释放 `31.7 GB`（`24.2 万+` 过期条目）。
3. **严格按用户 `21:54` 顺序推进 `S2-rev`（两波），并在首波 Tier 2 晋升同步恢复端到端基线与控制 `.zig` 增长**：
    - W391 收口提交推送后，立即按 `HANDOFF.md` 分两波执行 `S2-rev`（第一波直调能力 + 测试 + Tier 2 `stage0`，第二波全仓迁移 + 删无参能力 `use*` hooks + Tier 2 `stage0`）。
    - 在 `S2-rev` 第一波 Tier 2 晋升时同步补测 `calc.zx`（冷/暖/热）与 `boot_cold` 端到端 `zray -> bin` 指标；新增编译器分析逻辑直接写入 `.zx`/`.rx`，**严禁再将分析逻辑拆成多个 `<50L` `.zig` 文件堆叠**，并在 `S2-rev` 第二波瘦身清理或后续进入 `S4` 前逐步将 W388–W391 冗余编译器 `.zig` 迁回 `.zx`/`.rx`（如遇跨模块复杂编译报错可适度使用最多 2–3 个 `workspace="inherit"` Swarm worker 并行分析/改写以减少单会话上下文膨胀，用完即 `swarm(action="kill")`）。
4. **保持手工 `/goal` 模式继续推进**：
    - `20f57593` 为手工开启的 `/goal` 会话，不适用 120m / 4 压缩 / 1200 步硬上限，严禁误停或调用 `relay_goal_session.py`。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
