# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 2B` `[x]`，`Stage 2C` `S2-C1` / `S2-C3` `[x]`，`S2-C2` 精确错误集与 BCE `[x]`，仅余 `S2-C2` SIMD/原地集合算子待收口并触发 `Stage 2` Tier 2 不动点与固定引导器刷新；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2b-clean-stage2/bin/zxc-bootstrap`（`12.39 MB`，SHA-256 `4257bc9fc4a8349655ff726e3d725b6849c54bf82e9f02616648a08d932adae1`）。
- **最新实测（`S2-C2a` `stage2` · `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4` · 零 Zig 旁路）**：
    - `smoke_stage1.py --timeout 30`：`stage1` 通过（`wall = 8.69s` / `max_rss = 541 MB` / `bin = 12.49 MB`）；clean `stage2`（由 `stage1` 四分片自编产出）通过（**`wall = 8.61s`** / **`max_rss = 533 MB`** / **`bin = 11.44 MB`**，较 `S2-C1` `11.63 MB` 再降 `-0.19 MB`，较 `S2-C3` `12.43 MB` 缩小 **`-0.99 MB / -8.0%`**）。
    - `stage2` `ZXC_PROFILE=1` 分阶段剖析：冷跑总耗时 **`7,294 ms`**（`7.29s`）、**`max_rss = 532 MB`**（`05a_facts_done = 354 ms` 零额外 RSS 抬升），`03_infer = 2,991 ms`，`05c_uniqueness = 2,136 ms`，`06b_funcs = 796 ms`，`emit = 3,451 ms`，`write = 326 ms`。

## 2. 本波已完结项（`Stage 2C` `S2-C2a` `[x]`）

1. **`core/error_effects` `u64` 位图格推导 + `proven_bounds`**：
    - `error_effects/{const,materialize,expression/{intrinsic,visit},collect/*,functions/*}.zx` 按 `u64` 位图传播内置错误并在 SCC 收口后单次物化；`proven_bounds[index] == true` 直接剔除 `IndexOutOfBounds`。
2. **`genz/analysis/bounds/` 支配区间与循环归纳 BCE + `@branchHint(.cold)` + `.ptr[@intCast(...)]`**：
    - 新增 `bounds/{prove,step_block,step_branch_expr,step_expr,extract,check,key,remap_key,...}.zx`，以 `delta` 缓冲与就地 `pop` 维持栈唯一性（`+0 MB` `05a_facts` RSS）；接线直接下标（`expressions/read/*`）与字段投影下标（`access/projection/*`）；`guard/failure.zx` 前置 `@branchHint(.cold);`，`index/value.zx` 与 `emit_index.zx` 统一生成 `.ptr[@intCast(...)]`。
3. **Tier 1 全量验证与审计全绿**：
    - 新增 `packages/test/tests/ir/s2c2_bce_effects_test.zig` 接入 `test-midend-opt`；`stage1`/`stage2` `smoke_stage1.py`、`packages/compiler` `zig build test`、`packages/test` Batch 1–3、`audit_wave.py`（`AUDIT=PASS`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 3. 下一步 10x–100x 核心架构聚焦（在当前手动 `/goal` 会话直接续跑）

1. **`Stage 2C` `S2-C2b` + `Stage 2` Tier 2 封关刷新固定引导器**：
    - 补全 `genz/src/analysis/simd/`（整数位运算向量等剩余补口）与集合原地算子（独占 `.filter` 原地紧缩、同尺寸 `.map` 原地覆写、独占 `.splice` 原地平移）；完成后勾选 `S2-C2` 与 `Stage 2`，执行 Tier 2 三阶段自编译不动点（`stage1 == stage2 == stage3`）、5 清单逐字节等价与固定 `stage0` 刷新（使后续直接享用 `<= 11.4 MB`、`S2-C1` + `S2-C2` 全量自举加速）。
2. **`Phase A2` & `Phase B2`（冲刺冷态 `max_rss <= 150 MB -> 30–50 MB`）& `Stage 4`**：
    - 拆分 `execution_genz_facade` 4 个巨型按值变体；消除 `source_graph` 双次构建、并行化 `03_infer`/`05a_facts`、按模块/SCC 流式释放 Arena；完成后收口 `Stage 4`（`S4-A1/A2/B1/C3 std:json/D4`），清空 `docs/todos_diagnosis.md` 后进入 `docs/todos_self_hosted.md`。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`。
