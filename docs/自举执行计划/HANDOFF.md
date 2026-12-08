# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** 达标收口，余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 9 · 干净 `stage2` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py`（`stage2`）：**`wall = 7.66s`（较 `8.15s` `-0.49s`）/ `max_rss = 230 MB` / `bin = 11.38 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1 /usr/bin/time -l`（空 `out+cache`）：**`6.55s real`（较 `6.77s` `-0.22s`）、`27.66s user`（`-1.37s`）、`2.86s sys`、`404.38B` 退休指令（`-23.74B / -5.5%`）、`max_rss = 231.14 MB`（`242,368,512 B`，较 `239.56 MB` `-8.42 MB`）、`peak memory footprint = 223.36 MB`（`234,211,128 B`，较 `231.13 MB` `-7.77 MB`）**。
    - 分阶段显著收益：`05c1_settle_done` 首轮 `1,162 -> 927 ms`（`-20.2%`）且 `note 54 -> 30 MB`（`-24 MB`），`05c` 全段 `1,853 -> 1,558 ms`（`-15.9%`），`06b_funcs_done` 峰值降至 `+231 MB`（`-8 MB`）；`execution.json` `emit 3,863 -> 3,477 ms`（`-386 ms`）。
    - 全 5 清单（`collections`、`growth`、`host`、`execution`、`main`）、`packages/compiler` 与 `packages/cli` 单测、`packages/test` 9 套定向套全绿。

## 2. 本波已完结项（`100x Phase B2` Part 9）

1. **清除 `05c` 死表 `usage.plan` 保留与 `Query` 复制**：证实 `levels/usage.zx` 的 `sites/query` 回退不可达并物理删除 `sites/query.zx`，将 `Facts` 瘦身为 `{ slot_first, states }` 省去 `retain.zx` 14 组 `usage.plan` 数组深拷贝（`lasting` `54 -> 30 MB`），同步将 `slot: u32` 直接传入 `sites/role.zx` 消除 `sites/consumes.zx` 约 1 KB `Query` 结构复制。
2. **`sites/classify.zx` 快路径与 `05c` 工作池收紧**：加入 `push_repeated.zx` 覆盖空站点、单站点、全观察与一致站点免循环快路径；`Ring.max_threads 10 -> 12`，收紧 `ahead.zig`/`bodies.zig`/`visits.zig`/`driver.zig` 临时 arena 保留上限（`512/256 -> 128/64 << 10`）。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 10 -> `Phase C1+C2`）

1. **前端构图去重、类型求解与 `03e` 降耗降峰（当前 `6.55s / 231 MB -> <= 3–4s / <= 150 MB`）**：
    - **`02a_prefetch_done`（`note=97MB`、`+110 MB` 增量）**：核查 `shared_generation.zig` + `project.zig` 两次 `source_graph.build` 去重与 `execution` vs `main` 469 个共享模块重复分析。
    - **`03e_compile_done`（`1,739 ms`）、`03d_solver_done`（`740 ms`）、`03b_sigs_done`（`472 ms`）与 `05c1` 余留 `927 ms` / `06b_funcs` `704 ms`（`+231 MB` 最高峰）**。
2. **后续主线（按前置顺序推进）**：`Phase B2` 达标收口 -> `Phase C1+C2`（内容寻址模块级二进制缓存 + 冷/热 Honest Floor 证明）-> `S4-A2b` -> `S4-B1` -> `S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
