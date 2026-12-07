# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 2B` 已全量 `[x]` 完结，已解锁 `Stage 2C` `S2-C1..C3`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2b-clean-stage2/bin/zxc-bootstrap`（`12.39 MB`，SHA-256 `4257bc9fc4a8349655ff726e3d725b6849c54bf82e9f02616648a08d932adae1`，Tier 2 三阶段不动点 + 5 清单 `8,268` 文件逐字节一致 `PARITY_EXACT`）。
- **最新实测（`stage2b-clean-stage2` · `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4` · 零 Zig 旁路）**：
    - 4 轮冷跑 `smoke_stage1.py --timeout 30`: **`STAGE1_SMOKE=PASS`**（`wall = 8.45s–8.47s` <= 12.0s / **`max_rss = 507–515 MB`** <= 1200MB，较 `805 MB -> 651 MB` 再降 **`-136 to -144 MB`** / `infer 3,080–3,103 ms` / `emit 4,463–4,498 ms` / `bin 12.39 MB` <= 13.0MB）。
    - `stage1` `ZXC_PROFILE=1` 分阶段剖析：`01_inputs +295ms (93MB)`, `02a_prefetch +150ms (290MB)`, `03_infer +2,875ms (511MB)`, `04_prepare +45ms (12 核并行)`, `05a_facts +249ms`, `05c_uniqueness +3,223ms`, `05b_entries_plan +28ms`, `06_types +93ms (0 MB 瞬时峰值)`, `06b_funcs +786ms`, `07_write +287ms`; 冷跑 `8.09s` / `511.2 MB` raw (`506.5 MB` footprint)；热增量（populated `out+cache`）：**`46 ms` / `29.3 MB`**（`176x` 加速 / `17.4x` RSS 降低）。

## 2. 本波已完结项

1. **`Stage 2B` 全量封关与引导器刷新**：
    - `packages/genz/src/analysis/types/state/*` 原地 `BuildState`、`packages/compiler/src/backends/zig/output.zig` 独立 `TypeShardsPrepare` 按页 Arena 并物理删除 `render_decls.zx`，将 `06_types_done` 此前 `+100 MB` 瞬时峰值彻底清零（`632 MB -> 511 MB`）。
    - `packages/genz/src/zx/render.zig` `prepareWithWorkspace` 12 核并行、`cache.zig` `empty_disk` 冷目录零系统调用快路径、`modules.zig` 并行 `scanSourceCalls`、`commit.zx` 开放定址与一次性 `page_allocator` 页归还（`04_prepare 220 -> 45 ms`、`09_persist 216 -> 5 ms`）。
    - `packages/compiler/src/{zx/frontend/parse.zig,zx/modules/parse_cache.zig,rx/analysis/**}` 与 `packages/genz/src/{analysis/uniqueness/**,zx/uniqueness/**,node/blocks.zig}` 热循环去 COW 与 `page_allocator` 收敛（全程零 `.zx`/`.rx`->Zig 旁路）。
    - 依 [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) 完成规则/计划修订、三阶段不动点（`4257bc9f...`）、5 清单 `8,268` 文件零差异并刷新 `.cleanup-keep` 第 1 行。

## 3. 下一步 10x–100x 核心架构聚焦（在当前手动 `/goal` 会话直接续跑）

1. **首选 `Stage 2C`（`S2-C3` 单趟 DAG 参数化 `Summary(f)` + `S2-C1`/`S2-C2`）**：
    - 实测当前 `05c_uniqueness_done` 仍占 **`3,223 ms`**（占冷 `wall` ~40%）；严格按正向 `.rx`/`.zx` 自举架构实现单趟 DAG `Summary(f)`（消除全局 `Settle -> Demand` 循环并存入 `ZXCM`）以及细粒度 `PlaceKey` / `write_prefix`，从算法层把 `uniqueness` 砍低一个数量级。
2. **紧随 `perf_rss_100x_diagnosis.md` Phase A2 / Phase B2 / Phase C1–C2**：
    - 拆分 `execution_genz_facade` 4 个巨型按值变体（消解 `819 KB __const` 与 `236 KB` 栈帧）；
    - 推进单模块流式 `O(1)` 工作集（`511 MB -> <= 150 MB -> 10–30 MB`）、去重 `execution`/`main` `469` 共享模块、压缩 `9.06 MB` `types.zig`/`types/`；
    - 建立内容寻址模块级二进制 IR/emit 零拷贝缓存与冷/热 Honest Floor 量化证明（先小范围试点实测，再扩面）。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`；`packages/test` 多目标并发使用 `-j4` 防触发 12 GB OOM 守护。
