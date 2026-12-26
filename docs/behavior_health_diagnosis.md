# 行为健康诊断

- **最新更新时间**：`2026-12-26 17:07`
- **当前状态**：**健康（无止损项；含 `test` 缓存膨胀清理提醒与 `DX-69` 登记）**（活跃会话 `6c62c18b` 按 `CODEX_DELEGATION=on` / `high` `fast` 推进 `BT-24` 并发池与每线程 `WorkerSlab`，发现 `brc_10m` 跨页释放段错误后未带病提交、已切回 `stage1` 先行验证修复）。
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核查概况（15:08–17:07）

- **进展与性能**：`15:38` 与 `16:17` 完成 2 笔提交（`cbdb0befe`、`0f6abb1bc`，均 `PROD_ZIG: +0 -0`），完成 `Map.withCapacity`、`zx.Arena` 有界大块缓存与嵌套 `Arena` 共享根池，以及 `DX-68(1)` `branchCols` 去重；`zxc-bootstrap` 降至 **`14.10 MiB`**（`-16,416 B`），`smoke_stage1.py` 稳在 **`10.17–10.26s / 253–254 MB`**（低于 `320–335 MB` 基线），**7/7 非 1BRC `MVS-6` 与 `BT-21` 全线过线**（`interner_100k` `0.361ms / 0.85x` Blood、`12.62 MiB / 1.49x` Blood；`forest_lru_64x64` RSS `1.26x`）。`DX-65`/`DX-66`/`DX-67` 均已闭环，`test-fs2b` 正常随核心套件执行；`DX-63`/`DX-68(2)` 保持待用户确认。
- **并发与卫生**：`run_codex.sh --list-active` 为空，历史 Codex 子代理均已及时回收；零 worktree、零残留 `--serve`（当前 `zig` 子进程属 `plan-642` `stage1` 重建）。**风险点**：总缓存从 `35.5G`（11:05）→ `86.5G`（15:08）→ **`125G`（17:03，2 小时 `+38.5G`）**，其中 `packages/test/.zig-cache` 独占 **`88G`**（`o/` `75G` 共 `5,172` 项、`tmp/` `7.0G`、`z/` `6.3G`），余盘 `550Gi`。
- **源码深挖（`(g)` 已登记 `DX-69`）**：
    1. **局部微包装与 `no_start: 0` 样板**：`packages/genz/src/analysis/parallel_map_runtime/ast/branch_if.zx`（18L）新建了局部 `branchIf` 包装，全仓 `packages/genz/src/` 共有 `104` 个文件、`231` 处手写 `no_start: 0, no_count: 0`；宜在 `@/ast/emit/` 统一抽取 `branchIf`。
    2. **`WorkerSlab` 尾页残留与 `ParallelPool` 多余唤醒**：`emit_run_worker.zx:103-119` 每次 `parallelMap` 在栈上新建 `WorkerSlab`（`65,472 B` 页），同 `Arena` 高频调用会残留未用尾页直到外层复位；`emit_parallel_pool_dispatch.zx:83-129` 每次固定重置 `pending = bg_count` 并唤醒全部后台线程。
    3. **测试盲区与校验顺序**：`plan-642` 初轮在运行 `brc_10m` 前先跑完 `stage2 -> stage3` + 12 套件，直到 `brc_10m` 才暴露 `> 64 KiB` 跨页释放 `SIGSEGV`；当前已补溢出测试并切回 `stage1` 先行验证。

## 2. 后续提醒（不打断当前 `stage1` 构建）

1. **当前验证完成后顺带清理 `packages/test/.zig-cache`**：本轮提交前后清理过期 `packages/test/.zig-cache/{o,tmp}`（现 `88G`，总缓存 `125G`），防止磁盘持续膨胀。
2. **确认 `WorkerSlab` 跨边界测试矩阵**：补测跨 `16 KiB` 阈值双向 `resize`/`remap` 及 `alignment > 64` 直通路径，并在后续跑 `stage2 -> stage3` 前用 `stage1` 连同 `brc_10m` 复现一并验过。
3. **后续按 [todos_self_hosted.md](todos_self_hosted.md) `DX-69` 收敛**：删除局部 `branch_if.zx`、在 `@/ast/emit/` 抽共享 `branchIf`，并按需收紧 `WorkerSlab` 尾页复用与 `active_bg` 唤醒；`DX-63`/`DX-68(2)` 继续保持待用户确认状态。
