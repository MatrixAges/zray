# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`docs/todos_diagnosis.md` 尚未全部 `[x]`；严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器（保持未动）**：`.zig-cache/verification-tmp/stage2b-p0-recovered-stage2/bin/zxc-bootstrap`（`12.35 MB`，SHA-256 `c8da5be8a0285cb4e7d02c581d3044af7b93cbd043885c0ba4f13a761c3d1da6`，`Wave 163` 三阶段不动点）。
- **最新实测（`stage1` · `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py --timeout 30`: `STAGE1_SMOKE=PASS`（`wall=10.61s` <= 12.0s / **`max_rss=651MB`** <= 1200MB, 较基线 `805MB` 净降 **`-154 MB`** / `bin=12.38MB` <= 13.0MB）。
    - `ZXC_PROFILE=1` 分阶段剖析：`01_inputs_done +303ms/92MB`, `02a_prefetch_done +152ms/292MB(note=178MB)`, `03_infer_done +3110ms/485MB(-50MB)`, `04_prepare+05a_facts+05b_basis +457ms/485MB`, **`05c_uniqueness_done +3880ms(-706ms)/532MB(-131MB)`**, **`06_types_done +91ms/632MB(+100MB瞬时)`**, `06b_funcs_done +875ms/651MB`, `07_write_done +188ms/651MB`; `infer 3251ms, emit 5301ms(-716ms), write 182ms`。

## 2. 本波已验证根因与已完成项

1. **`Uniqueness` 调度与热循环（`packages/genz/src/zx/uniqueness/*`, `packages/genz/src/analysis/uniqueness/function/*`）**：
    - 修复队列唤醒/满队早退、`.Settle` 自顶向下逆序遍历（visits `83,911 -> 64,705`）、`Round.Revisions` 与 `cold_memo` 解耦、`Intake.run` 无锁探查 memo 命中、二分查 `GrowthRows`、开放定址 `Pending` 查找、紧缩 `Carried`、消灭 COW `.with()` 克隆并收敛 `memory.loadAtomicCell`（`bad_mem=0`）；`05c_uniqueness_done` 降至 `3,880 ms`（`-706 ms`）。
2. **`UniquenessFunctionPrepare` 45–129 MB 准备期 `prepare_scratch` COW 爆炸（`order/`, `sites/`）**：
    - 剖析确认此前 `05c` `max_rss` 尖峰 `663–728 MB` 由 `order/`（未弹栈 $O(P^2)$ + `Definition.Input` 拷贝）与 `sites/`（`classify`/`borrow_uses/solve`/`publish` 循环内 `ListUpdate` COW 克隆）8 worker 并发叠加造成；重构为本地 LIFO 栈与无别名有序归约后，`05c_uniqueness_done` 峰值直降至 **`532 MB`**（`-131 MB`）。
3. **`06_types_done` 与前端 Arena 收紧（`types.zig`, `blocks.zig`, `type_shards/`, `library/root.zig`, `shared_generation.zig`, `parse_cache.zig`, `mixed/`）**：
    - 跳过未用 `2.82 MB` `type_ast.text`、分离 `AbiDefinitions`/`node_block_collect` scratch、Zig 侧 `64 KB` 分片渲染声明文本、进入 `emit` 前 `Result.compact()` 将 `analyzed.arena` 从 `165 MB` 压紧并释放为 `35 MB`、`SyntaxChunk` 12 模块一组引用计数释放并保持 12 核并发与主线程 `state.scratch` 复用；`03_infer_done` 降至 `485 MB`。

## 3. 下一步唯一聚焦建议（先最小试点实测，达标 `<= 600 MB` 与 `< 7.92s` 后刷新 `stage2` 并勾选 `todos_diagnosis.md` 第 193 行）

1. **优先单轨试点 1（破 `<= 600 MB`）：定位并消除 `06_types_done`（`532 MB -> 632 MB`, `+100 MB`）瞬时峰值**
    - 现场在 `library.zig:147-155`、`genz/src/zx/modules.zig`（`typeDeclarationNodes`）、`output/type_shards/prepare.rx`（`$in.ast != null` 相关未跳过路径）及 `output.zig:82-104`（`renderDeclarationSlices`）实测，查清为何 `06_types_done` `cur_rss` 仅 `331 MB` 却瞬时抬高 `max_rss` `+100 MB` 到 `632 MB`（以及 `06b_funcs_done` `632 -> 651 MB`）；打掉该瞬时峰值后 `main.json` `max_rss` 将直接落入 `<= 550 MB`（远优于 `<= 600 MB` 目标）。
2. **顺手清理与下一性能轨（`Uniqueness` `< 2.5s` / `emit < 3.63s` / `wall < 7.92s`）**：
    - 检查并物理删除零引用死文件 `packages/compiler/src/backends/zig/output/type_shards/source/render_decls.zx`（`git grep render_decls packages/` 零引用）；
    - 先用单切片试点推进 `.Plan` 阶段并行化或消除剩余 `4` 个大函数在 `UniquenessFunctionPrepare`（`prepare_scratch` 仍有单个 `138 MB`/`66 MB` 峰值）与 `order`/`sites` 中的耗时/内存开销；
    - 两项达标（`max_rss <= 600 MB` 且 `emit < 3.63s` / `wall < 7.92s`）后，跑一次 **Tier 2 三阶段自编译不动点**，刷新 `.cleanup-keep` 第 1 行固定 `stage2`，勾选 `docs/todos_diagnosis.md` 第 193 行并解锁并行组 `Stage 2C`（`S2-C1..C3`）。

## 4. 环境与卫生备忘

- 所有工作区修改已通过 Tier 1 关键验证、`smoke_stage1.py`（`STAGE1_SMOKE=PASS`）、`audit_wave.py --diagnosis-gate --check-serve`（`AUDIT=PASS`）及 `check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）；临时 `[PROBE]` 已全部清零，`packages/test` 多目标并发注意使用 `-j4` 以免叠加超出 `run_bounded.py` 12 GB OOM 护栏。
