# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 **`100x Phase A2`** `[x]`；余 `100x 冷态架构升级 (Phase B2 / C1+C2)` 及 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase A2` Tier 1 `stage1` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap`：**`wall = 7.22s`、`max_rss = 562 MB`、`bin = 12.50 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1`（空 `/tmp` `out+cache`）：`wall = 7.21s`、`user = 31.55s`（`-1.25s`）、retired instructions `463.95B`（`-20.4B / -4.2%`）、`max_rss = 568 MB`；`02a_prefetch_done = +293 MB`、`03_infer_done = +568 MB (dt=2.83s)`、`05c_uniqueness_done = 2.04s`。

## 2. 本波已完结项（`100x Phase A2` `[x]`）

1. **`genz_emit_facade` 转为 TaggedUnion 并淘汰 4 个无调用死操作**：
    - 移除 `Printer`/`PrinterSelection`/`GatewayStorage`/`GatewayEntrySource`，`Input` **`5,464 B -> 984 B`（-82.0%）**、`Output` **`568 B -> 88 B`（-84.5%）**、`main` 生成函数文件 **`3,836 -> 3,711`（-125 文件）**。
2. **`execution_genz_facade` 4 大巨型按值变体拆离 + `value_block_register` 合并**：
    - `LowerParallel`/`ExecuteTransform`/`LowerLoop`/`ExecuteStatementTraversal` 迁至 `execution_genz_heavy_facade`，`value_block_register` 并入 `requests_facade`（`entries.zig` 净变 `0`），常规 `execution_genz_facade` 包体 **`5,136 / 4,600 B -> 2,840 / 2,864 B`**（**-44.7% / -37.7%**）。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2`）

1. **立即推进 `Phase B2`（目标冷态 `max_rss` `562 MB -> <= 150 MB -> <= 10–30 MB`、消解前端/推断 RSS 峰值与重复构图）**：
    - 基于 `ZXC_PROFILE=1` 实测热点（`01_inputs -> 02a_prefetch_done +293 MB`、`03_infer_done +568 MB / dt=2.83s`、`05c_uniqueness_done 2.04s`、`07_write_done 0.55s`）：
        - Step 1 Pilot：先排查并消解 `shared_generation.zig` / `source_graph` **两次 `02a_prefetch_done`**（见实测日志 `+155ms / 183MB` 与 `+5ms / 183MB` 重复触发！）及在进入 `emit` 前释放一次性前端/推断 scratch Arena，并用冷态 `smoke_stage1.py` + `ZXC_PROFILE=1` 实测确认净收益；
        - Step 2：推进 `03_infer` 并发化与 `O(1)` 模块流式工作集、以及 `execution`/`main` `469` 共享模块去重与 `types.zig`/`types/` 压缩；严守“先最小切片试点再扩面、性能波不与新功能混做”。
    - 待 `Phase B2` 与 `Phase C1+C2` 达成阶段性冷态跃迁后，再独立分波推进 `S4-A2b`、`S4-B1`、`S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/child_process/allocation.zig` 与 `fs/metadata_test.zig` 在完整 `test-standard-resources` 中预存编译失败（留待 `S4-D4` 清零）。
