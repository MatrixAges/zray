# 自举接力交接单（固定单文件，每波覆写）

> 本文件仅保留**当前基线**与**下一大波执行计划**，每波提交推送前覆写更新，禁止堆叠流水账。

## 当前已验收基线

- **最新完成波次**：Wave 134（详情见 [wave-134.md](waves/wave-134.md)，总表见 [README.md](README.md)）
- **固定 Stage 0 引导器**：`.zig-cache/verification-tmp/wave134/stage2/bin/zxc-bootstrap`
    - SHA-256：`d87fc996371773c57cba9fea5fbcb85c1b2a8794cc74923e5e972136658f44e4`（Stage 1/2/3 三阶段与 15,102 个重生成 Zig 文件逐字节一致）
- **最新关键指标**：
    - 独立生成入口：`566`（较 Wave 133 净退役 12 个）
    - 正式路径 `@ptrCast`：`744`（净减 10）
    - 冷 `main` 三轮中位数：墙钟 `4.59s`，总 CPU `17.19s`（低于 `17.59s` 红线 `0.40s`），峰值 RSS `1.69 GB`（较 Wave 133 降 `82.6 MB`）
- **本波已打通的关键底座**：
    - 内部含 Store 入口的带类型 `State` 伴生模块生成与共享源码 `.store.rx` 初始化器发布已落地，且在 0 / 4 分区下均通过 `uniqueness_flow_solve`、`uniqueness_program`、`rx_traverse_flow` 编译与既有 ABI 核验。
    - `packages/genz/src/analysis/facts/sources/collect.zx` 已改为平坦游标缓冲循环，消除 Wave 133 的 `O(N^2)` 内存尖峰。

## 下一大波目标（Wave 135 — 单波做足大步幅再集中验收）

核心原则：**本会话只做 Wave 135 这一整波，但要通过 2–3 轮 4 并发开发把改动规模攒够大（目标净删非测试 Zig ≥ 1,000 行且增删比 ≤ 0.22），再跑一次串行 7 步全量验收，验收推送后覆写本文件并立刻运行 `relay_goal_session.py` 交棒结束。**

### 轨道 A（核心底座 + 首个真实消费端落地）：Ordered Multi-Edit / Buffered-Loop Store Reuse & `uniqueness_flow_solve` 迁至生成 `State`

1. **生成器 Store 能力补齐（全在 RX/ZX，严禁把规划逻辑写回 Zig）**：
    - 在 `packages/genz/src/analysis/uniqueness/order/*`、`analysis/statements/emit/sparse_*`、`analysis/collections/update/sparse_*`、`analysis/iteration/mutation/*`、`analysis/store/{claim,request/commit}/*` 补齐：
        - 同一 setter 内多字段 / 多次 `.with` 与 `.push(x)[0]` 的有序准备与失败原子提交（所有检查、分配与结果绑定必须在 `region.zx` 首次变更已发布状态前完成）；
        - 经证明独占的 setter 顺序缓冲循环复用独占列缓冲（容量不足时私有几何扩容并仅拷贝一次前缀）；
        - **`bool[][]` 描述符列外层槽位替换**（替换外层不可变行描述符，不改写行内容，供 `Flow.{held,text_held,written}` 使用）。
    - 同步推进 `packages/compiler/src/backends/zig/fingerprint/const.zx` 与 `state/publication/const.zx` 版本号，并在 `test-rx-store-loop` / `test-rx-memory-state` / `test-store-reclamation` 补齐重复下标、append-then-update、中间读取、零迭代、强制扩容、活跃快照、以及第二次写入失败不破坏首次已发布状态的回归用例。
2. **消费 `wave134/stage2` 已生成的 `entry.State` 迁移 `uniqueness_flow_solve`**：
    - 将 `packages/genz/src/zx/uniqueness/flow/execution.zig` 中的 `Host.commit`、`solveLayer`、`publishMemo`、`Fixpoint` 迁入 `packages/genz/src/analysis/uniqueness/flow/solve/{run,layer,memo_row,recursive}.rx` 与 `execution.store.rx`，通过生成的 `entry.State` / `Request` 闭环执行初始化、分层访问、Memo 发布与递归收敛（严格保留受保护的 `packages/genz/src/zx/uniqueness/flow.zig::buildLayers`、`packages/genz/src/analysis/partition`、`packages/genz/src/analysis/uniqueness/atomic` 以及 seed 路径）。

### 轨道 B / C / D（与轨道 A 并行的纯净大步 Zig 消除，确保整波 `PROD ZIG` 增删比 ≤ 0.22）

每条轨道各自独占互不重叠的 `--owns`，仅吸收手写 Zig 业务逻辑到已有 RX/ZX 入口或成体系新入口，每文件非测试 Zig 净增 ≤ 0、槽位增删比 ≤ 0.18、零 seed 改动、零越界：

- **轨道 B（Genz 其余高体量手写模块）**：
    - `packages/genz/src/zx/value_call/analysis.zig`、`packages/genz/src/zx/function_analysis.zig`、`packages/genz/src/zx/invocation/execute.zig`、`packages/genz/src/zx/transform/execution.zig`、`packages/genz/src/zx/construction/publication.zig`、`packages/genz/src/zx/tasks/worker.zig`、`packages/genz/src/node/import_module.zig`。
- **轨道 C（Compiler 混合分析与模块管线）**：
    - `packages/compiler/src/rx/analysis/project/mixed/{ahead,state,zx}.zig`（注意：严禁触碰 `record.zig` 搞 `std.mem.asBytes`/`memory.borrowU8Range` 透传）、`packages/compiler/src/zx/modules/*` 剩余纯逻辑模块。
- **轨道 D（CLI 剩余手写编排与配置模块）**：
    - `packages/cli/src/cli/lint/semantic.zig`、`packages/cli/src/cli/project/scopes/state.zig`、`packages/cli/src/cli/sources.zig`、`packages/cli/src/cli/rx/{type_sources,preparation/project}.zig`、`packages/cli/src/cli/toolchain.zig`、`packages/cli/src/package/manifest.zig`。

### 后续储备（Wave 136+）

- 将 `uniqueness_program`（`program/{driver,visits}.zig` + `work.zig` + `memo.zig` + `trace.zig`）与 `rx_traverse_flow`（`project/{flow,constraints}.zig` + `flow_compile/traversal.zig`）迁至生成的 `entry.State` 伴生模块，并视冷基准决定是否引入有界动态并行切片分派。

## 执行与交棒硬约束速查

1. **批量托管**：1–4 并发开发与串行全量收口一律用单条后台命令调用 `python3 skills/codex-executor/scripts/run_codex_batch.py`（并发 `--stall-sec 900 --max-sec 2700`，串行收口 `--stall-sec 1500 --max-sec 5400`），**严禁用 `schedule` 每 10–15 分钟唤醒查活**；提示词用 `write_file` 落 `/tmp/`。
2. **独立审计**：统一跑 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve`，严禁粘贴内联 `python3 -c` 审计脚本。
3. **一波一会话**：Wave 135 验收、提交（英文 `feat(...)`，绝不含 `Wave`/`wave`）并推送后，先覆写本文件为 Wave 136 交接单并提交推送，再运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 开新会话并**立即停止本会话**。
