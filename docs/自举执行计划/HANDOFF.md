# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** 达标收口，余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 7 · 干净 `stage2` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py`（`stage2`）：**`wall = 7.85s` / `max_rss = 278 MB`（较 `291 MB` -13 MB）/ `bin = 11.36 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1 /usr/bin/time -l`（空 `out+cache`）：**`6.72s real`、`29.12s user`、`2.76s sys`、`428.74B` 退休指令、`max_rss = 277.83 MB`（`291,323,904 B`，较 `289.14 MB` -11.31 MB）、`peak memory footprint = 269.77 MB`（`282,871,752 B`，较 `284.59 MB` -14.82 MB）**。
    - 分阶段显著收益：`03e_compile_done` `+289 -> +209 MB`（**-80 MB**）、`04_prepare_done` `dt +53 -> +36 ms` 且 `+278 -> +209 MB`（`+180 MB` 尖峰清零）、`05a_facts_done` `dt +349 -> +272 ms` 且 `+288 -> +209 MB`（**-79 MB**）、**`00_start..06_types_done` 全程 `max_rss <= +225 MB`**；此前被顶棚遮盖的末段双峰暴露为 `06b_funcs_done`（`cur +201 -> max +247 MB`）与 `07_write_done`（`cur +161 -> max +277 MB`）。
    - 全 5 清单（`collections`、`growth`、`host`、`execution`、`main`）、`packages/compiler` 与 `packages/cli` 单测、`packages/test` 9 套定向套全绿。

## 2. 本波已完结项（`100x Phase B2` Part 7）

1. **语法生命周期释放与并发窗口预取**：`parse_cache.releaseSyntax` 保留仍有 `chunk` 节点的源文本免重复 SHA-256 并新增 `prefetchSlice`；`project.zig` 与 `mixed/{ahead,mixed}.zig` 于 `03b` 后与窗口滚动间释放旧 AST，`03e` 压降 `-80 MB`。
2. **中端与表分析 COW 扁平化**：重构 `inline/expression/copy` 消零 `04_prepare_done` `+180 MB` 尖峰；扁平化 `state/{duplicates,grown_table,has_list,records,row_storage,small_value_table,queries/build}`、`types/layout` 嵌套循环并重置 `uniqueness/ahead.zig` `prepare_scratch`。
3. **`analysis/bounds/` 零堆分配热路径**：删除 5 个 `push_*` `Frame[]` 小分配文件，抽离标量 `simple_{stmt,expr}.zx` 并将 `Scope` 展开并入 `step_expr.zx`，`prove.zx` 直接复用 `s.frames`，消灭 `357,512 × 320B`（`248 MB` `arena_cap`）分配，`05a_facts_done` 降峰 `-79 MB`。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 8 -> `Phase C1+C2`）

1. **末段双峰突破（立即把全局冷 `max_rss` 压入 `<= 225 MB` 甚至 `< 200 MB`）**：
    - 剖析并消解 `06b_funcs_done`（`+247 MB`、`647 ms`）与 `07_write_done`（`cur +161 -> max +277 MB`、`315 ms`）的并行瞬时峰值（避免生成/写盘期间叠加缓存多份副本）。
2. **构图去重与冷墙钟突破（当前 `6.72s` 压向 `<= 3–4s`）**：
    - **前端图与常驻内存（`02a_prefetch_done` `note=97MB`、`+110 MB` 增量）**：核查 `shared_generation.zig` 与 `project.zig` 连续两次 `source_graph.build` 与 `SyntaxChunk` 体积；核查 `analyzed.arena`（`93 -> 32 MB`）。
    - **后端唯一性与前端热路径耗时**：剖析 `05c1_settle_done`（首轮 `1,168 ms` / `05c` 合计 `~1.86s`）、`03e_compile_done`（`1,716 ms`）、`03d_solver_done`（`745 ms`）与 `03b_sigs_done`（`468 ms`）。
3. **后续主线（按前置顺序推进）**：`Phase B2` 达标收口 -> `Phase C1+C2`（内容寻址模块级二进制缓存 + 冷/热 Honest Floor 证明）-> `S4-A2b` -> `S4-B1` -> `S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
