# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** 达标收口，余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 5 · 干净 `stage2` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py`（`stage2`）：**`wall = 7.94s` / `max_rss = 291 MB`（较 `356 MB` -65 MB，较 `562 MB` -271 MB） / `bin = 11.36 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1`（空 `out+cache`）：`6.92s real`、`29.11s user`、`2.51s sys`、**`max_rss = 298.75 MB`（`313,262,080 B`，`peak memory footprint = 290.8 MB` / `304,941,192 B`，较 `343.7 MB` `-52.9 MB`）**；`01_inputs_done` `+61 MB`（`-32 MB`）、`02a_prefetch_done` `+171 MB / note=97MB`（`-41 MB`）、`03e_compile_done` `+283 MB`（`-52 MB`）、`03f_compact_done` `+86 MB`（`-49 MB`）、`04_prepare_done` 瞬时峰值归零（`+97 MB cur`）、`07_write_done` `+298 MB`（`-53 MB`）。
    - 全 5 清单（`collections`、`growth`、`host`、`execution`、`main`）、`packages/compiler` 与 `packages/cli` 单测、`packages/test` 9 套定向套全绿。

## 2. 本波已完结项（`100x Phase B2` Part 5）

1. **一次性前端内存按阶段及时清退（`packages/compiler/build/`）**：
    - `Files.text_arena`（`page_allocator`）+ `Resident.initOneShot()` / `releaseOneShotFrontend()`，与最小 `FinalizeStage`（剥离 `.source`/`.digest`）及 `one_shot_inputs` 隔离；在 `01_inputs_done` 前释放 `generate_parser.zig` `arena`，在 `03f_compact_done` 释放 `parse_cache`/`modules`/`files`/`one_shot_inputs`，并在 `emit` 生成 `bundle` 后即刻释放 `32 MB` `library_arena`。
2. **Split AST 源借用（`parse.zig` / `parse_cache.zig`）**：
    - `parseAnalysisModuleSplit` 改为零拷贝借用（`Work.fill` 传入常驻寿命更长的 `self.sources[row].source`）；`document_check` 依赖 `.comments` 故保持 `.omit_comments = false`。
3. **`Inline` 主循环线性化（`packages/genz/src/analysis/inline/{run,rebuild}.zx`）**：
    - `run.zx` 改为直接 `current = match frame.op { ... }`、`rebuild.zx` 用链式 `.push` 取代 `.concat([...])`，彻底抹平 `04_prepare_done` `+206 MB` 瞬时峰值。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 6 -> `Phase C1+C2`）

1. **冷墙钟突破（当前 `6.92s` 压向 `<= 3–4s`）与亚 200 MB RSS 攻关**：
    - **后端唯一性/生成耗时**：`05c1_settle_done` 首轮 `1,157 ms`（`05c` 合计 `~1.85s`）、`05a_facts_done` `346 ms`、`06b_funcs_done` `674 ms`，与 `07_write_done`（`+161 MB -> +298 MB` 瞬时峰，可核查 `cache.startWriting()` 与 `tree.write()` / `BootstrapMirror` 峰值并发）。
    - **前端分析耗时与构图去重**：`03e_compile_done`（`1,533 ms`，含 `ownership/ir/references.zx` 全表循环；`max_rss +283 MB`）、`03d_solver_done`（`747 ms`）、`03b_sigs_done`（`466 ms`）与 `source_graph.build` 连续双次调用。
2. **后续主线（按前置顺序推进）**：`Phase B2` 达标收口 -> `Phase C1+C2`（内容寻址模块级二进制缓存 + 冷/热 Honest Floor 证明）-> `S4-A2b` -> `S4-B1` -> `S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
