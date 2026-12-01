# 自举接力交接单（固定单文件，每波覆写）

> 本文件仅保留**当前基线**与**下一大波执行计划**，每波提交推送前覆写更新，禁止堆叠流水账。

## 当前已验收基线

- **最新完成波次**：Wave 136（详情见 [wave-136.md](waves/wave-136.md)，总表见 [README.md](README.md)；全部三阶段、十项串行回归、治理审计及 `< 1.75 GB` Peak RSS 回归修复均已通过，唯冷 `main` 总 CPU 中位数 `17.42s` 较 `17.30s` 目标高 `0.12s`，仍低于 `17.59s` 硬红线 `0.17s`）
- **固定 Stage 0 引导器**：`.zig-cache/verification-tmp/wave136/stage2/bin/zxc-bootstrap`
    - SHA-256：`6ff3544eb4cbfde2eb2f633af02f1935731447d3a9c5c1f025343928eace3db5`（ReleaseSmall 四分区 Stage 1/2/3 与八份清单 + 标准 ABI 共 15,058 个重生成 Zig 文件逐字节一致；另按 [wave-136.md](waves/wave-136.md) 于 `.zig-cache/.cleanup-keep` 暂留 `.zig-cache/verification-tmp/wave135/stage2/bin/zxc-bootstrap` 供 CPU 复测）
- **最新关键指标**：
    - 生产 Zig 累计：本波净减 `1,412` 行（`+470 / −1,882`，增删比 `0.24973433`，单文件最大净增 `+11`，`seed` 净变 `0`）
    - 独立生成入口：`546`（八份清单按名称去重，较 Wave 135 净减 7 个）
    - 正式路径 `@ptrCast`：`718`（较 Wave 135 净减 6 处）
    - 越界口径：`mutable_opaque` `2` / `opaque` `1`（`AtomicRows`）、业务 `.d.zx` 声明 `51`（含 Std `241`）、RX `host.*` `0`、`.store.rx` `132`（非 CLI `102`）、`void` ZX `156`（授权 setter `155` / 纯校验 `1` / 越界 `0`）、原子读取 `8`
    - 冷 `main` 三轮中位数：墙钟 `4.70s`，总 CPU `17.42s`（同场 Wave 135 `17.15s`，Wave 80 基线 `3.01s / 14.59s`，差值 `+1.69s / +2.83s`），峰值 RSS **`1,725,841,408 B`**（三轮最大 `1,731,674,112 B`，较同场 Wave 135 `2,487,238,656 B` 下降 `761,397,248 B` / 较 Wave 135 验收降 `789,397,504 B`，稳压回 `< 1.75 GB` 目标内）
- **本波已打通的关键底座**：
    - 修复了 Wave 135 峰值 RSS 退化：`flow/solve` 预备稀疏槽位更新改为提前经 `row_index.zx` 扩展为 `u64` 避免无效整行重分配；一次性引导分析状态使用 `smp_allocator`、函数缓存与生成/发布临时区在 link libc 时复用 `c_allocator`，使 Peak RSS 从 `2.49–2.52 GB` 降至 `1.73 GB`。
    - Genz 收口 `expressions/evaluate` 缓冲统一入口、`collections/pop` 与 `workflow` 跨度记录、`allocator/emit`、`entry/public`、类型缓存及 `uniqueness/work` 反馈；Compiler 与 CLI 继续推进 `statements`、`delivery`、`link/artifact`、`compilation/cache`、`library/analysis`、`build/native`、`project/scopes` 与 `rx/execution/backend` 迁移。

## 下一大波目标（Wave 137 — 单波做足大步幅再集中验收）

核心原则：**本会话只做 Wave 137 这一整波，先通过 1–2 轮高效率并发开发把改动规模攒足（目标净删非测试 Zig ≥ 1,000 行、增删比尽量 ≤ 0.22、严格 ≤ 0.25），补齐 CPU 裕度后跑一次串行 7 步全量验收，更新文档、全量提交推送并覆写本文件后立刻运行 `relay_goal_session.py` 交棒结束。**

### 轨道 A（性能与 CPU 收口）：将冷 `main` 总 CPU 压回 `≤ 17.30s` 并稳守 `< 1.75 GB` Peak RSS

1. **定域优化冷 `main` 总 CPU（`17.42s -> ≤ 17.30s`，严守 `17.59s` 红线与 `< 1.75 GB` 峰值 RSS）**：
    - 重点核查 `packages/compiler/src/rx/analysis/program/statements.zig` 逐模块 `page_allocator` 临时 arena 开销与 `packages/compiler/build/resident/{service,state}.zig`、`shared_generation.zig` 分配器分层：在不回流业务、不令 Peak RSS 反弹突破 `1.75 GB` 的前提下消除热点反复分配/映射成本。
    - 待 Wave 137 复测达标后，可按清理规范退场 `.zig-cache/verification-tmp/wave135/stage2` 仅保留最新通过 Stage 2。

### 轨道 B / C / D（互不重叠的大步正向 Zig 消除，每槽位严格控制 `+` 行）

严禁编写 `+20/-25` 微型 Zig ABI 包装，只做端到端高净删比迁移（每保留非测试 `.zig` 净增 `≤ 50`，`*_seed.zig` 净变 `≤ 0`，零越界）：

- **轨道 B（Genz 高体量非 seed 模块）**：
    - `packages/genz/src/zx/uniqueness/program/{driver,visits}.zig`、`work.zig`、`memo.zig`、`trace.zig` -> `packages/genz/src/analysis/uniqueness/*` RX/ZX/`<Store>`（严禁触碰 `packages/genz/src/analysis/uniqueness/atomic/` 与 `partition/`）。
    - `packages/genz/src/zx/lower.zig`、`types.zig`、`state_value/analysis.zig`、`functions/body.zig`、`module/execution/frame.zig`、`iteration.zig`、`iteration/execution/frame.zig` -> 对应 `packages/genz/src/analysis/` 流程（严禁破坏 `analysis/iteration/mutation` 及已有 `<Store>` 稀疏复用）。
- **轨道 C（Compiler `rx/` 与前端/验证垂直收口）**：
    - 推进 `packages/compiler/src/rx/analysis/project/{flow,constraints}.zig`、`flow_compile/`、`inference/types.zig`、`project/prepare.zig`、`program.zig`、`program/statements.zig` 与 `packages/compiler/src/verification/root.zig` 向 RX/ZX/`<Store>` 迁入，并保持 `.store.rx` 修改后冷生成一致性。
- **轨道 D（Compiler `backends/zig` / `zx/modules` 与 CLI 余量清扫）**：
    - 推进 `packages/compiler/src/backends/zig/{library,cache,modules,output}.zig`、`zx/modules/{project,parse_cache,link,native}.zig`、失联入口退役（`entries.zig`），以及 `packages/cli/src/package/store.zig`、`cli/compilation/{state,emit}.zig`、`cli/rx/{load,compile,collection}.zig`、`cli/build/native.zig`、`cli/watch*`。

## 执行与交棒硬约束速查

1. **批量托管**：1–4 并发开发与串行全量收口一律用单条后台命令调用 `python3 skills/codex-executor/scripts/run_codex_batch.py`（并发 `--stall-sec 900 --max-sec 1800–2700`，串行收口 `--stall-sec 1500 --max-sec 5400`），**严禁用 `schedule` 定时轮询**。
2. **独立审计**：统一跑 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve --verbose`；发现编译或治理违例直接派 Codex 修复，严禁主控手改业务大段源码。
3. **一波一会话**：Wave 137 验收、覆写本文件为 Wave 138 交接单、全量提交（英文 `feat(self-host): ...`，标题与正文绝不含 `Wave`/`wave`）并推送后，确认工作区干净且无 `--serve`/活跃槽位，运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 开新会话并**立即停止本会话**。
