# 自举接力交接单（固定单文件，每波覆写）

> 本文件仅保留**当前基线**与**下一大波执行计划**，每波提交推送前覆写更新，禁止堆叠流水账。

## 当前已验收基线

- **最新完成波次**：Wave 135（详情见 [wave-135.md](waves/wave-135.md)，总表见 [README.md](README.md)）
- **固定 Stage 0 引导器**：`.zig-cache/verification-tmp/wave135/stage2/bin/zxc-bootstrap`
    - SHA-256：`bdd050e96b4fa8254e8b8b33e973cf0a1d324572511dfcd0e00377756511da42`（Stage 1/2/3 三阶段与 15,043 个重生成 Zig 文件逐字节一致）
- **最新关键指标**：
    - 生产 Zig 累计：本波净减 `1,117` 行（`+370 / −1,487`，增删比 `0.2488`，单文件最大净增 `+2`，seed 净变 `0`）
    - 独立生成入口：`553`（较 Wave 134 净退役 13 个）
    - 正式路径 `@ptrCast`：`724`（净减 20）
    - 冷 `main` 三轮中位数：墙钟 `4.63s`，总 CPU `17.18s`（低于 `17.59s` 红线 `0.41s`），峰值 RSS `2.52 GB`（`2,515,238,912 B`，较 Wave 134 升 `583.5 MB`，需在 Wave 136 优先收口）
- **本波已打通的关键底座**：
    - Store 生成器补齐同请求多列有序准备与失败原子提交、顺序缓冲循环独占列复用，以及 `bool[][]` 外层行描述符槽位替换（保留未改行借用，已修复增长准备复制只借用 Store 对象导致的复用失效），并补齐 `test-rx-store-loop` / `test-rx-memory-state` / `test-store-reclamation` 回归。
    - `uniqueness_flow_solve` 已迁入 `entry.State` / `Request` 闭环执行初始化、分层访问、Memo 收集与递归收敛，并经 0/4 分区编译与运行探针验收。

## 下一大波目标（Wave 136 — 单波做足大步幅再集中验收）

核心原则：**本会话只做 Wave 136 这一整波，先通过 2–3 轮 3–4 并发开发把改动规模攒够大（目标净删非测试 Zig ≥ 1,000 行、增删比 ≤ 0.22，并压回峰值 RSS），再跑一次串行 7 步全量验收，验收推送后覆写本文件并立刻运行 `relay_goal_session.py` 交棒结束。**

### 轨道 A（核心消费端 + 内存回归收口）：`uniqueness_program` / `rx_traverse_flow` 迁入 `entry.State` 与 RSS 压降

1. **排查并压降 Wave 135 引入的 `+583.5 MB` 冷 `main` 峰值 RSS 退化**：
    - 重点排查 `packages/compiler/src/rx/analysis/program/statements.zig`（模块降级结束统一释放替代逐语句释放）与 `packages/genz/src/analysis/uniqueness/flow/solve/` 的临时内存生命周期；恢复及时释放/复用并将冷 `main` 峰值 RSS 压回 `≤ 1.75 GB` 水平，同时保持冷 `main` 总 CPU `≤ 17.30s`（严守 `17.59s` 红线）与三阶段固定点一致。
2. **消费 `entry.State` 迁移 `uniqueness_program`**：
    - 将 `packages/genz/src/zx/uniqueness/program/{driver,visits}.zig`、`work.zig`、`memo.zig`、`trace.zig` 中的 `Host.commit` 跳板与编排/状态机迁入 `packages/genz/src/analysis/uniqueness/program/*` RX/ZX/`<Store>`，通过生成 `entry.State` / `Request` 闭环执行。
    - 视需要保留受保护目录 `packages/genz/src/analysis/uniqueness/atomic/` 与 `packages/genz/src/analysis/partition/` 零改动，严禁触动 `seed` 路径。

### 轨道 B / C / D（与轨道 A 完全不相交的纯净大步 Zig 消除，每槽位增删比 ≤ 0.18）

严禁编写 `+20/-25` 微型 Zig ABI 包装，只做端到端高净删比迁移（每保留非测试 `.zig` 净增 `≤ 50`，`*_seed.zig` 净变 `≤ 0`，零越界）：

- **轨道 B（Genz 其余高体量非 seed 模块）**：
    - 迭代集群：`packages/genz/src/zx/iteration.zig`、`packages/genz/src/zx/iteration/execution/frame.zig`、`packages/genz/src/zx/iteration_value/root.zig`、`packages/genz/src/zx/iteration_value/result.zig`（收尾）-> `analysis/iteration/{workflow,fields,layout,projection,resources,types,result}/*`（严禁触碰 `analysis/iteration/mutation` 及 `store/*`）。
    - 执行与降低：`packages/genz/src/zx/tasks/worker.zig`、`packages/genz/src/zx/aggregate.zig`、`packages/genz/src/zx/scope.zig`、`packages/genz/src/zx/module/execution/frame.zig`、`packages/genz/src/zx/modules.zig`、`packages/genz/src/zx/entry.zig`、`packages/genz/src/zx/types.zig`、`packages/genz/src/zx/statements/traversal/host.zig`、`packages/genz/src/zx/collections/branch.zig`。
- **轨道 C（Compiler `rx/` 垂直迁移：`rx_traverse_flow` 与类型/约束/流程）**：
    - 消费生成 `entry.State` 迁移 `rx_traverse_flow`（`packages/compiler/src/rx/analysis/project/{flow,constraints}.zig` + `flow_compile/traversal.zig`），并推进 `packages/compiler/src/rx/analysis/inference/types.zig`、`project/prepare.zig`、`flow_compile.zig`、`program.zig`、`rx/modules.zig`（严禁触碰 `mixed/history/record.zig`、`backends/zig/*`、`entries.zig` 由轨道 D/集成管理）。
- **轨道 D（Compiler `verification` / `backends/zig` / `zx/modules`）**：
    - 继续吸收 `packages/compiler/src/verification/root.zig`、`packages/compiler/src/backends/zig/{library,cache,modules,output}.zig`、`packages/compiler/src/zx/modules/{project,parse_cache,link,native,source_signature}.zig` 与 `packages/compiler/src/zx/analysis/types/resolve.zig` 中的纯 Zig 逻辑，并在 `packages/compiler/build/entries.zig` 退役失联入口。

## 执行与交棒硬约束速查

1. **批量托管**：1–4 并发开发与串行全量收口一律用单条后台命令调用 `python3 skills/codex-executor/scripts/run_codex_batch.py`（并发 `--stall-sec 900 --max-sec 2700`，串行收口 `--stall-sec 1500 --max-sec 5400`），**严禁用 `schedule` 每 10–15 分钟唤醒查活**。
2. **独立审计**：统一跑 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve --verbose`，严禁粘贴内联 `python3 -c` 审计脚本。
3. **一波一会话**：Wave 136 验收、覆写本文件为 Wave 137 交接单、全量提交（英文 `feat(self-host): ...`，绝不含 `Wave`/`wave`）并推送后，运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 开新会话并**立即停止本会话**。
