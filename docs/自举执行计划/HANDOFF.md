# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** 达标收口，余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 8 · 干净 `stage2` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py`（`stage2`）：**`wall = 8.15s` / `max_rss = 227 MB`（较 `278 MB` -51 MB / -18.3%）/ `bin = 11.38 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1 /usr/bin/time -l`（空 `out+cache`）：**`6.77s real`、`29.03s user`、`2.80s sys`、`428.12B` 退休指令（`-0.62B`）、`max_rss = 239.56 MB`（`251,199,488 B`，较 `277.83 MB` -38.27 MB / -13.8%）、`peak memory footprint = 231.13 MB`（`242,354,048 B`，较 `269.77 MB` -38.64 MB / -14.3%）**。
    - 分阶段显著收益：`07_write_done` `124 MB` `tree_scratch` 尖峰完全打平（`dt 315 -> 271 ms`、`cur_rss +160 MB`、`max_rss +277 -> +239 MB` 不再高于 `06b`）；`06b_funcs_done` 降至 **`+239 MB`**（较 `+247 MB` `-8 MB`）；`05c3` 保持 `+225 MB`。
    - 全 5 清单（`collections`、`growth`、`host`、`execution`、`main`）、`packages/compiler` 与 `packages/cli` 单测、`packages/test` 9 套定向套全绿。

## 2. 本波已完结项（`100x Phase B2` Part 8）

1. **`genz/printer` 零堆分配快路径 + 分片渲染防拷贝**：`genz/src/printer/chunks.zx` + 内聚模块 `chunks/{empty_frame,emit_name,expand,push_binding,push_expr}.zx` 为热声明/表达式节点免去临时 `Frame[]` 分配；`type_shards` `alias_batch_size` 提至 `512` 且单块 `push`；扁平化 `type_shards/{components,scope/*,render/aliases}` 与 `partition/root/{indexed_modules,modules}`（物理删除 `alias_value.zx` 与 `item.zx`），彻底消零 `07_write_done` 峰值。
2. **`06b_funcs_done` 并发发射工作池峰值收紧**：`modules.zig` 每线程 `arena.reset(512<<10 -> 128<<10)`、发射提交批次 `batch_size 512 -> 128`，`TypeScratch.expr_scratch.reset(256<<10 -> 64<<10)`，`06b` 降至 `+239 MB`。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 9 -> `Phase C1+C2`）

1. **冷墙钟与剩余峰值双突破（目标：冷 `main` `6.77s -> <= 3–4s`、`239 MB -> <= 150 MB`）**：
    - **后端唯一性耗时与峰值**：剖析 `05c` 唯一性（合计 `1,853 ms`，首轮 `05c1_settle_done` `1,162 ms`、`05c3` `cur +217 MB / max +225 MB`）。
    - **前端图与类型求解/编译热路径**：核查 `02a_prefetch_done`（`note=97MB`、`+110 MB` 增量）、`shared_generation.zig` + `project.zig` 两次 `source_graph.build`、`execution` vs `main` 469 个共享模块重复分析，以及 `03e_compile_done`（`1,701 ms`）、`03d_solver_done`（`746 ms`）、`03b_sigs_done`（`476 ms`）。
2. **后续主线（按前置顺序推进）**：`Phase B2` 达标收口 -> `Phase C1+C2`（内容寻址模块级二进制缓存 + 冷/热 Honest Floor 证明）-> `S4-A2b` -> `S4-B1` -> `S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
