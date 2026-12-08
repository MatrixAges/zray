# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** 达标收口，余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 12 · 干净 `stage2` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py`（`stage2`）：**`wall = 6.63s`（较 `6.76s` `-0.13s`）/ `max_rss = 229 MB` / `bin = 11.38 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1 /usr/bin/time -l`（空 `out+cache`）：**`5.36s real`**（独立冷 `main` **`5.35s real`**，较 `5.51s` **`-0.16s`** 再创仓内冷跑新低）、`428,810–429,576 page reclaims`（`-8.9k`）、`max_rss = 231.2–236.5 MB`，输出与基线逐字节零差异（`FINAL_DIFF_ZERO=PASS`）。
    - 分阶段收益：`01_inputs_done` 由 `348 ms` 降至 **`232 ms`（`-116 ms`）**，`05c1` 首轮由 `946 ms` 降至 **`882 ms`**，`03b_sigs_done` 由 `482 ms` 降至 **`457 ms`**。
    - 全 5 清单（`main 5.35s`、`execution 6.99s` 突破 7s、`host 0.28s`、`collections 0.14s`、`growth 0.21s`）、`packages/compiler` 与 `packages/cli` 单测、`packages/test` 10 套定向套全绿。

## 2. 本波已完结项（`100x Phase B2` Part 12）

1. **并行冷态源读取与 Blake3 摘要**：[files.zig](packages/compiler/build/resident/files.zig) 新增 `extra_arenas`、公开 `hash()` 与 `recordPreloaded()`；[generate_parser.zig](packages/compiler/build/generate_parser.zig) 在 `readRequestFiles` 一次性冷读取启用最多 12 线程并发读文件与算摘要，大幅削减 `01_inputs_done` 与全部小清单冷耗时。
2. **`05c` 扁平预构建与 `Reuse.apply` 无变更短路**：[driver.zig](packages/genz/src/zx/uniqueness/program/driver.zig) 在 `.OpenRounds` 扁平 12 核饱和预构建所有活跃 `Unit.facts`，[visits.zig](packages/genz/src/zx/uniqueness/program/visits.zig) `Reuse.apply` 增加等价只读预扫短路。
3. **`03b` 持久化 `sig_arena` 与空导出表面快路径**：[analysis/types.zig](packages/compiler/src/zx/analysis/types.zig)、[project.zig](packages/compiler/src/zx/modules/project.zig) 与 [source_signature.zig](packages/compiler/src/zx/modules/source_signature.zig) 持久化复用 `sig_arena` 并跳过空增量/空表面二次 facade 调用。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 13 -> `Phase C1+C2`）

1. **直接消解 `05c` 第 2–5 轮 `prepare_summaries.rx` 全量重置（直削 `~350–400 ms`）**：
    - `Settle #2`（`240 ms`）与 `Settle #3–5`（各 `57 ms`）因 [prepare_summaries.rx](packages/genz/src/analysis/uniqueness/work/round/prepare_summaries.rx) 每轮重启把全表重置为 `All` 令 `cold_revise` 全量标脏 `11,577+` 体；改为增量仅重标本轮 `Demand` 增长涉及的子图可直接跳过大量无谓重访。
2. **`03e_compile_done`（`1,372 ms`）与 `06b_funcs_done`（`714 ms`）热点与峰压拆解（目标 `5.35s / 229 MB -> <= 3s / <= 150 MB`）**：
    - 细剖 `03e` `ahead.exec` / `pubZX`（及 `+231 MB` 峰值）与 `06b` `gen=637ms`，随后完成 `469` 共享模块去重、`Phase C1+C2` -> `S4-A2b` -> `S4-B1` -> `S4-D4`。
    - 当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`（`packages/test` Batch A/B 使用 `-j2` 防 12 GB 进程组总量看门狗触顶）。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
