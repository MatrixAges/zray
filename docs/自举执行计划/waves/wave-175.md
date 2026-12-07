# Wave 175 收口记录（Tier 1 · 纯 `100x` 冷态 RSS/耗时波 · `Phase B2` Part 2 唯一性工作集、分块批处理与 `order/walk` $O(E^2)$ 消除）

> 基线：`42bbaaf0c`（Wave 174 / `Phase B2` Part 1）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新特性混入、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（Pilot 1 -> Pilot 2 -> Pilot 3b + `validateTypes` 修复）

1. **Pilot 1（唯一性求解 `VisitBatch` 512 分块、ping-pong `batch_arenas[2]` 与并发屏障修复）**：
    - `packages/genz/src/zx/uniqueness/program/visits.zig`：`visits.batch` 按 `chunk_limit = 512` 分块调度，引入局部 `work_scratch` 与按项 64 KB 复位 `reuse_scratch`，并将 `.settled` / `applied.changed` 深拷贝至 `batch_alloc`，消除整轮持久化 `round_alloc` 持有大切片。
    - `packages/genz/src/zx/uniqueness/program/driver.zig`：引入 ping-pong `batch_arenas[2]`（256 KB 保留上限）并在 `FinishRound` 补充永久 `ZXC_PROFILE=1` 标记 `05c1_settle_done` / `05c2_demand_done` / `05c3_plan_done`（含 `worker.lasting` MB 注记）。
    - `packages/genz/src/zx/uniqueness/ahead.zig`：为 `Pool.runBatch` 增加 `batch_workers` 原子计数屏障与 `.seq_cst` 关闸，修复背靠背 `chunk` 并发退出竞态。
2. **Pilot 2（`c_allocator` + `render.zig` 64 窗分块复位 + `profile.zig` `cur_rss`）**：
    - `packages/core/src/profile.zig`：macOS 下补充 `std.c.task_info(MACH.TASK.BASIC.INFO)` 实时 `cur_rss` 读数。
    - `packages/compiler/build/resident/service.zig` & `packages/compiler/src/zx/modules/parse_cache.zig`：`link_libc` 启用时一次性 `Resident` 与 `default_backing` 改用 `std.heap.c_allocator`。
    - `packages/genz/src/zx/render.zig`：`prepareWithWorkspace` 并行内联窗口改为 64 项分批（`window_chunk = 64`）并 256 KB 上限复位工作区。
3. **Pilot 3b（`analysis/uniqueness/order/walk.zx` $O(E^2)$ COW 消除）**：
    - `packages/genz/src/analysis/uniqueness/order/walk.zx` & `packages/genz/src/analysis/uniqueness/order/walk/apply_batch.zx`：由于 `sites/enter.zx` 条件臂环缓冲上限 `arm_capacity = 4`，原 `walk.zx` 尾部的 3 段连续 `if (current.push_batch.count >= 1/2/3)` 在循环内连续压入 3 个条件臂挤掉 `if (detailed)`，导致 `sites/exclusive.zx` 无法证明分支互斥并退化为 5 个 `edge_*` 列表全量 `Usage.Shared`（每次 `zxReserveExclusive` 前置 `.cap = 0`）。抽出 `applyBatch(...)` 后 `order/walk` 生成代码中 `.cap = 0` 与 `zx_weaken_*` 全部清零。
4. **`validateTypes` 递归类型栈缓冲修复（`execution.json` 修复）**：
    - `packages/compiler/src/zx/ir/validate.zig`：`validateTypes` 原先固定传 `2048` 字节栈上 `FixedBufferAllocator` 且 `catch unreachable`；当存在前向/递归类型时（`execution.json` 达 `8353` 行）`value_cycles.zx` 分配 `color: u8[]` 触发 `OutOfMemory`。改用 `BufferFirstAllocator` 挂载局部 `ArenaAllocator`（`c_allocator` / `page_allocator`）+ `catch return false`（非递归类型仍保持 0 堆分配），恢复 5 清单全绿。

## 2. 实测对比、测试与门禁结果

| 指标（`stage1` · 冷 `main.json` · 空 `/tmp` `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |                 Wave 174 基线 (`42bbaaf0c`) |                                    Wave 175 (本波实测) |                        变化 |
| --------------------------------------------------------------------------------------------------- | ------------------------------------------: | -----------------------------------------------------: | --------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                                          | `7.16s`–`8.14s` / `503–504 MB` / `11.20 MB` |                    **`8.02s` / `477 MB` / `11.20 MB`** | **`-26 to -27 MB` max_rss** |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`)                                                               |                          `6.84s` / `29.28s` |                                 **`6.70s` / `28.86s`** |     **`-0.14s` / `-0.42s`** |
| `03e_compile_done` (`max_rss`)                                                                      |                                   `+455 MB` |                                          **`+415 MB`** |                **`-40 MB`** |
| `05c1_settle_done` .. `05b_entries_plan_done` (`max_rss`)                                           |                `+501 MB` (`05c_uniqueness`) |         **`+415 MB`** (`05c1..05c3` 峰值停在 `415 MB`) |                **`-86 MB`** |
| 全程 `max_rss`（`ZXC_PROFILE=1`）                                                                   |                 `501 MB` (`05c_uniqueness`) | **`475 MB`** (`498,679,808 B`，迁移至 `06_types_done`) |                **`-26 MB`** |

- **5 清单冷编译（空 `/tmp` `out+cache`）**：`collections.json`、`growth.json`、`host.json`、`execution.json`（`infer 4854ms, emit 3631ms, write 338ms`）、`main.json`（`infer 3022ms, emit 3075ms, write 318ms`）— **5/5 PASS**。
- **Tier 1 测试矩阵**：`packages/compiler` `zig build test` 及 `packages/test` `test-slice-views`、`test-midend-opt`、`test-type-validation`、`test-standard-json`、`test-recursive-types`、`test-tagged-union`、`test-contracts` — 全部 PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +205/-106 NET=+99`、`MAX_SINGLE +28`、`SEED_NET=+0`、`EFF_RX_ZX +13 (unref=0)`、`entries=+0`、`ptrCast=+1`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。
