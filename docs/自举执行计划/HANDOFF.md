# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** 达标收口，余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 4 · 干净 `stage2` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py`（`stage2`）：**`wall = 7.94s` / `max_rss = 356 MB`（较 `461 MB` -105 MB，较 `562 MB` -206 MB） / `bin = 11.38 MB`** — **`STAGE1_SMOKE=PASS`**（`stage1` 为 `7.93s / 450 MB / 11.13 MB`）。
    - `ZXC_PROFILE=1`（空 `out+cache`）：`6.63s real`、`28.72s user`、`2.70s sys`、**`max_rss = 351.6 MB`（`368,721,920 B`，`peak memory footprint = 360,401,080 B` 较 `457.8 MB` `-97.4 MB`）**；`03e_compile_done` 峰值由 **`+441 MB` 降至 `+335 MB`（`-106 MB`）**，全编译新峰转移至后端 `04..09`（`07_write_done` `+351 MB`，`05c1_settle_done` `1150ms` / `note=53MB`，`06b_funcs_done` `662ms`）。
    - 全 5 清单（`collections`、`growth`、`host`、`execution`、`main`）冷编译、`packages/compiler` 单测（带 `-Dstage0`）与 7 套 `packages/test` 目标套全绿。

## 2. 本波已完结项（`100x Phase B2` Part 4）

1. **`duplicates.zx` 紧凑列式表去装箱**：
    - `packages/genz/src/analysis/state/duplicates.zx` 向下 BFS 仅对 `has_list && Kind.Object && field_count <= 7` 保留非装箱，使 `Local.expressions`（7 字段）与 `Local.symbols`（5 字段）保留 `ValueList` 扩容能力而大表维持装箱。
2. **`Analyzer` 遍历链路线性化**：
    - 拆出 `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/dispatch.zx` 并整理 `expressions/traversal/{walk,enter,conditional}.zx`、`calls/enter.zx`、`statements/traversal/walk.zx` 与 `bindings/value.zx`，消除 `StructUpdate` 与 `arm_capacity` 引起的 `zx_weaken_*` `.cap = 0` 归零。
3. **`expressions/hints/` 纯 `Role.observe` 借用**：
    - `packages/compiler/src/zx/analysis/analyzer/expressions/hints/{model,enter,known,field_fact}.zx` 将只读 `context` / `facts` 移出可变状态结构体，恢复 `Local.expressions` 2 倍几何扩容（试点期 `promote.zx` `zx_scratch` 由 `87 MB` 降至 `25 MB`）。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 5 -> `Phase C1+C2`）

1. **专攻剩余两大高水位：`04..09` 后端（`+351 MB` 峰 / `~3.3s`）与 `02a_prefetch_done`（`+216 MB`）/ `ownership/ir/references.zx`**：
    - `05c1_settle_done`（`1150ms`, `note=53MB`）与 `06b_funcs_done`（`662ms`, `+172 -> +251 MB`）成为新的第一峰值与主要后端耗时；结合 `02a_prefetch_done`（`107 MB` -> `+216 MB`）与 `references.zx`（`42M/build` 扫描循环）做精准 `AllocProbe` 与热路径消减，将冷态 `main.json` `max_rss` 继续压向 `<= 250 MB`、冷墙钟压向 `<= 4s`。
2. **后续主线（按前置顺序推进）**：`Phase B2` 达标收口 -> `Phase C1+C2`（内容寻址模块级二进制缓存 + 冷/热 Honest Floor 证明）-> `S4-A2b` -> `S4-B1` -> `S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/child_process/allocation.zig` 与 `fs/metadata_test.zig` 在完整 `test-standard-resources` 中预存编译失败（留待 `S4-D4` 清零）。
