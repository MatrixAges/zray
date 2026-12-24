# 行为健康诊断

- **最新更新时间**：`2026-12-24 15:05`
- **当前状态**：**健康 / 无待处理纠偏项**（上轮 `13:05` 四项纠偏已全部消解；本轮深挖新发现 3 处底层隐患已直接合入 `docs/todos_self_hosted.md` **`DX-45`**，继续当前原任务即可）
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 近两小时执行复核（13:05–15:05）

- **上轮纠偏已全部闭环**：
    - `audit_wave.py --wave-gate` 全部 6 处阻断已清零（`task-45328` 通过），`mut` 前端与独占律检查器已完整提交并推送（`db0a3acce`，`13:43`），`b1c87f2a` 方案文档已一并保留。
    - 2× 空载隔离 `smoke_stage1.py` 降至 **`11.67s / 11.56s`**（`648 / 639MB`、`15.87MB`，余量由 `0.01s` 恢复至 `0.33–0.44s`），随后已按要求单开代码生成性能波（`plan-601`：`CZ-1`/`CZ-2`/`CZ-5`），未与功能波混编。
    - `DX-44` 已合入 `docs/todos_self_hosted.md`；本周期派发的 3 个子执行器均已及时回收（`0` 活跃残留）；`.zig-cache/old-compiler-cache`（`27G`）已清除，`packages/test/.zig-cache` 由 `59G` 降至 **`33G`**，根分区可用空间升至 **`640Gi`**。
- **在途进展与关注点**：
    - `plan-601` 二阶段已生成全部 `13 + 3` 个入口并完成三阶段构建（`w601-stage2/3`），正在执行 `packages/cli` 构建与测试；生成 `.zig` 体积 **`60.64 MB -> 40.72 MB`（`-32.8%`）**、括号 **`~340 万 -> 479,756`（`-85.9%`）**、`zx_err_b=0`、`mod_yd4y2a7a` `zx_scratch_allocator=0`；临时 `unique.zx` 拆分已干净还原。
    - **待盯紧指标**：`w601-stage2/3` 二进制体积为 **`17,117,840 B`（`16.32 MB`）**，较 `w600-stage1`（`15.87 MB`）增 **`+0.45 MB`**；收口前须按计划补跑 2× 严格空载 `smoke_stage1.py` 实测耗时与峰值内存。
    - **`DX-44` 仍未清零**：`conformance-frontend`（`210/6,693`）与 `test-private-functions`（`2/13`）需在后续独立验证卫生波收口。

## 2. 已直接排入 `docs/todos_self_hosted.md` 的底层隐患（`DX-45`）

本轮源码核实触发 `(g)` 深挖，目标文件当时工作区干净，已直接写入 **`docs/todos_self_hosted.md` `DX-45`**（无需额外合入）：

1. `packages/compiler/src/backends/zig/regular_calls/scan_one.zx:15-38` 靠字符串回扫 `").call"` 识别常规调用（过渡桥税），应改为发射阶段输出结构化调用边并删除文本扫描。
2. `packages/genz/src/analysis/types/definitions/abi_import.zx:33`（`f08032af5`）改为 `exported: true` 被 `signature_plan/assemble.zx:28` 丢弃并暴露 `type_shards/scope/scan.zx:53-55` 漏判 `state.rescan`；因 `scripts/smoke_stage1.py` 缺轻量 `zig ast-check` 与 `signatures.zig` `zx_abi` 导入断言，回归潜伏 21 次提交直至重建 `stage0` 才暴露。
3. `packages/compiler/build/standard_types.zig:10` 在 `-Dgenerated-partitions=0` 下共享单一 `zxc_standard` 导致 `std:sys/crypto` 跨子包 `Blake3State` 类型失配，当前仅靠 `cutoff/hash_*.zx` 与 `type_shards/digest.zx` 改调 `crypto.blake3` 规避，待从第一性原理统一 ABI 或按子包绑定。

## 3. 继续执行指引

- **无需中止或改道**：继续完成当前 `plan-601` 的 `cli` 构建、`packages/test` 测试、2× 空载 `smoke_stage1.py`、`audit_wave.py` 检查与提交（`docs/todos_self_hosted.md` 新增的 `DX-45` 随本轮一并收口即可）。
- 后续按队列推进 `MVS-3..7` 与独立 `DX-44`、`DX-45` 清理，并继续留意 `packages/test/.zig-cache`（当前 `33G`）增长。
