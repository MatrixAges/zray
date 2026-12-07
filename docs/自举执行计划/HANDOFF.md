# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 2B` `[x]`，`Stage 2C` `S2-C3` `[x]`，余 `S2-C1` / `S2-C2` 及后续 Stage；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2b-clean-stage2/bin/zxc-bootstrap`（`12.39 MB`，SHA-256 `4257bc9fc4a8349655ff726e3d725b6849c54bf82e9f02616648a08d932adae1`）。
- **最新实测（`S2-C3` `stage1` · `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4` · 零 Zig 旁路）**：
    - `smoke_stage1.py --timeout 30`：`STAGE1_SMOKE=PASS`（Run 1 `8.49s / 531 MB`，Run 2 post-AMFI **`wall = 7.33s`** / **`max_rss = 534 MB`** / `infer 3,068 ms` / **`emit 3,390 ms`** / `bin 12.43 MB`）。
    - `stage1` `ZXC_PROFILE=1` 分阶段剖析：冷跑总耗时 **`7,054 ms`**、`max_rss = 537 MB`；`05c_uniqueness_done = 2,128 ms`（较 `Stage 2B` `3,223 ms` 降 **`-1,095 ms` / `-34%`**），`03_infer = 2,877 ms`，`06b_funcs = 819 ms`。

## 2. 本波已完结项（`Stage 2C` `S2-C3` `[x]`）

1. **纯 `.rx`/`.zx` Tarjan SCC + 双向 DAG 分层 `VisitBatch` 求解**：
    - 新增 `topology/{tarjan,depths,bucket_sort,layers}.zx`、`work/round/{add_dirty,feedback_batch,take_layer,plan_chunk}.zx`、`program/driver/visit_batch.rx`，`ahead.zig` 新增 `Pool.runBatch`（`stride = 1` + 有界 `futexWake`），`visits.zig` 新增 `visits.batch`（worker 只读探测与无锁分析、主线程确定性合并提交）。
    - 修复 `init_deps.zx`/`settle.zx` COW 弱化、`visit.zx` `completion` 重复 `Context` 转换、`contributions.zx`/`outputs.zx` 循环外提与 `known` 短路、`merge.zx` 稳态跳过及 `classify.zx` 空站点短路。
2. **多级字段区间追踪回归测试与 $O(1)$ `write_prefix`**：
    - 在 `packages/compiler/tests/ownership/consumption_test.zig` 补齐兄弟结构体列表字段独立追踪单测；`order/{write_prefix,store_interference,store_getters}.zx` 实现按 Store 槽 $O(1)$ 写入前缀和干扰判定。
3. **全套 Tier 1 验证与审计全绿**：
    - `smoke_stage1.py` ×2、`packages/compiler` `zig build test`、`packages/test`（`test-type-validation`、`test-persistent-cache`、`test-semantic-cache`、`test-library-link`、`test-arena`、`test-verification`、`test-rx-runtime`）、`audit_wave.py`（`AUDIT=PASS`、`op_switch=+0`、`bad_mem=0`）及 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 3. 下一步 10x–100x 核心架构聚焦（在当前手动 `/goal` 会话直接续跑）

1. **`Stage 2C` `S2-C1` + `S2-C2`**：
    - **`S2-C1`**：三趟线性中端 Place/CFG 内联与 SROA（消除热循环结构体打包）、`loop.next` 原地覆写及空块折叠（`prepare.zig` / `iteration/` / `node/builder.zig`）；
    - **`S2-C2`**：`ErrorInternBitset` 精确错误集格、支配区间 BCE 剥离 `ErrorSet!` 与 SIMD/原地 `.filter`/`.map`/`.splice`，同步推进冷 `infer`（`3.06s`）与生成编译器自身冷耗时大幅下降。
2. **`Phase A2` & `Phase B2`（冲刺冷态 `max_rss <= 150 MB -> 30–50 MB`）**：
    - 拆分 `execution_genz_facade` 4 个巨型按值变体；消除 `source_graph` 双次构建、并行化 `03b_sigs`/`03d_solver`/`05a_facts`、按模块/SCC 流式释放 Arena，随后推进 `Stage 4` 与 `docs/todos_self_hosted.md`。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`。
