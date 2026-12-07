# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** Part 3，余 `Phase B2` 达标收口、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 2 Tier 1 `stage1` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap`：**`wall = 8.02s` / `max_rss = 477 MB`（较 `504 MB` -27 MB，较 `562 MB` -85 MB） / `bin = 11.20 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1`（空 `/tmp` `out+cache`）：`wall = 6.70s`（`-0.14s`）、`user = 28.86s`（`-0.42s`）、`max_rss = 475 MB`（`498,679,808 B`，`-26 MB`）；`03e_compile_done` 与 `05c1..05b_entries_plan_done` 峰值均已压至 **`+415 MB`**（`-86 MB`），现第一峰值已转入 **`06_types_done`（`+415 MB -> +475 MB`，`+60 MB` 瞬时峰值，`dt = 93ms`）**。
    - 全 5 清单（`collections`、`growth`、`host`、`execution`、`main`）冷编译、`packages/compiler` 单测与 7 套 `packages/test` 目标套全绿。

## 2. 本波已完结项（`100x Phase B2` Part 2）

1. **Pilot 1（`visits.zig` 512 分块、`driver.zig` ping-pong `batch_arenas[2]` 与 `ahead.zig` 并发屏障修复）**：
    - `visits.batch` 改按 512 分块并复用 `work_scratch` / 64 KB `reuse_scratch`，ping-pong `batch_arenas[2]` 收敛每轮瞬态切片峰值，`Pool.runBatch` 增加 `batch_workers` `.seq_cst` 退出屏障，`driver.zig` 增设 `05c1_settle_done` / `05c2_demand_done` / `05c3_plan_done` 常驻内存标记。
2. **Pilot 2（`render.zig` 64 窗分块 + `c_allocator` 接入 + `cur_rss` 打点）**：
    - `profile.zig` 增加 macOS `cur_rss` 采样，`Resident` 与 `parse_cache.default_backing` 启用 `c_allocator`，`render.prepareWithWorkspace` 按 64 项分块并将工作区按 256 KB 复位。
3. **Pilot 3b（`analysis/uniqueness/order/walk` $O(E^2)$ COW 消除）**：
    - 提取 `analysis/uniqueness/order/walk/apply_batch.zx`，避免 3 段连续 `push_batch` 条件分支挤爆 `arm_capacity = 4` 环缓冲，生成 Zig 中的 5 条 `edge_*` `.cap = 0` / `zx_weaken_*` 彻底清零，`05c1..05c3` 峰值由 `501 MB` 压降至 **`415 MB`**。
4. **`validateTypes` 递归类型栈溢修复（恢复 `execution.json` 与 5 清单全绿）**：
    - `packages/compiler/src/zx/ir/validate.zig` 将 `validateTypes` 的固定 2 KB 栈缓冲改为 `BufferFirstAllocator` 挂载局部 `ArenaAllocator` 并以 `catch return false` 兜底，解决前向/递归类型表超过 2 KB 触发 OOM UB 的问题。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 3 -> `Phase C1+C2`）

1. **消解当前第一峰值 `06_types_done`（`+415 MB -> +475 MB`，`+60 MB` 瞬时峰值，`38ms` `typeDeclarationNodes` 内部尖峰）**：
    - 实测 `type_arena` 返回前仅 `16 MB` 而 `06a_type_ast_done` 期间 `page_allocator` 瞬时冲高，先精准定位 `AbiDefinitions`（`typeDeclarationNodes`）内的精确瞬时热点并小切片试点压降至 `<= 415 MB`。
2. **压低 `03e_compile_done`（`+415 MB`）与前端/唯一性残余峰谷**：
    - 诊断 `mixed/ahead.zig` 中反复出现的高 `arena_delta`（`4–5 MB` `.rx` 编译）与高 `zx_scratch`（如 `promote.zx`、`bisimulate_object.zx`）以及 `sites/trace.zx` 大型函数准备开销，随后转入 **`Phase C1+C2`**（内容寻址模块级二进制缓存与冷/热 Honest Floor 量化证明）。
3. **后续主线（按前置顺序推进）**：`Phase B2` 达标收口 -> `Phase C1+C2` -> `S4-A2b` -> `S4-B1` -> `S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/child_process/allocation.zig` 与 `fs/metadata_test.zig` 在完整 `test-standard-resources` 中预存编译失败（留待 `S4-D4` 清零）。
