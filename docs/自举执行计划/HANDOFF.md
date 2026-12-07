# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 2B` `[x]`，`Stage 2C` `S2-C1` / `S2-C3` `[x]`，余 `S2-C2` 待收口并触发 `Stage 2` Tier 2 不动点与固定引导器刷新；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2b-clean-stage2/bin/zxc-bootstrap`（`12.39 MB`，SHA-256 `4257bc9fc4a8349655ff726e3d725b6849c54bf82e9f02616648a08d932adae1`）。
- **最新实测（`S2-C1` `stage2` · `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4` · 零 Zig 旁路）**：
    - `smoke_stage1.py --timeout 30`：`stage1` 通过（`wall = 9.78s` / `max_rss = 599 MB` / `bin = 12.43 MB`）；clean `stage2`（由 `stage1` 四分片自编产出）通过（**`wall = 8.56s`** / **`max_rss = 534 MB`** / **`bin = 11.63 MB`**，较 `12.43 MB` 缩小 **`-0.80 MB / -6.4%`**）。
    - `stage2` `ZXC_PROFILE=1` 分阶段剖析：冷跑总耗时 **`7,077 ms`**（`7.08s`）、`max_rss = 533 MB`；`06b_funcs_done = 754 ms`（较 `S2-C3` `819 ms` 再降 **`-65 ms / -7.9%`**），`03_infer = 2,927 ms`，`05c_uniqueness = 2,138 ms`，`emit = 3,314 ms`，`write = 323 ms`；`stage1` 自举生成 4 分片 `emit` 由 `6,054 ms -> 4,161 ms`（**-31.3%**）。

## 2. 本波已完结项（`Stage 2C` `S2-C1` `[x]`）

1. **Pass 3：空块折叠、未用纯引用绑定/求值跳过与不可变恒等别名消解**：
    - `ast/{context/block,finish,body/block}.zx`、`aggregate/{execute/finish_stored.zx,binding/result.rx}`、`iteration/scope/build.rx` 空块直接折叠；`scope/bindings/*` 传播 `mutable_symbols` 与 `aliased_used`；`statements/emit/{skip_binding.zx,skip_evaluate.zx,run.rx}` 提前跳过控制块未用纯 `Reference` 绑定与求值。
2. **Pass 2：`loop.next` 独占状态原地字段改写**：
    - `scope/reuse/verify_in_place.zx` 校闭链后直接在原状态字段改写，`iteration/workflow/execute/{assignment,assignment_value,discard_step,...}` 消除 `var updated_` 与回写拷贝（含捕获闭包 `OuterScope -> result: InnerScope` 透传）。
3. **Pass 1：全 DAG 自底向上内联、Tuple/Object SROA 与立即字面量投影折叠**：
    - `inline/order.zx` 迭代三色后序 + `inline/sroa/{slot,scan_use,check,apply}.zx` + `inline/expression/{pure_leaf,fold,build}.zx`。
4. **Tier 1 全量验证与审计全绿**：
    - `packages/test/tests/ir/s2c1_midend_test.zig`（`test-midend-opt`）入库；`stage1` / `stage2` `smoke_stage1.py`、`packages/compiler` `zig build test`、`packages/test` 分批（`test-midend-opt`、`test-contracts`、`test-type-validation`、`test-persistent-cache`、`test-semantic-cache`、`test-library-link`、`test-arena`、`test-verification`、`test-rx-runtime`）、`audit_wave.py`（`AUDIT=PASS`、`ptrCast=+0`、`bad_mem=0`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 3. 下一步 10x–100x 核心架构聚焦（在当前手动 `/goal` 会话直接续跑）

1. **`Stage 2C` `S2-C2` + `Stage 2` Tier 2 封关刷新固定引导器**：
    - 核查并补全 `S2-C2` 剩余项：`core/src/error_effects/`、新增 `genz/src/analysis/bounds/prove.zx`（支配区间与归纳变量 BCE、`@branchHint(.cold)`、全安全函数剥离 `ErrorSet!`）与 `genz/src/analysis/simd/` / 原地 `.filter`/`.map`/`.splice`；完成后执行 `Stage 2` 总体 Tier 2 三阶段自编译不动点（`stage1 == stage2 == stage3`）、5 清单逐字节等价与固定 `stage0` 刷新（使下波直接享用 `11.63 MB` / `-31.3% emit` 与 `S2-C2` 收益）。
2. **`Phase A2` & `Phase B2`（冲刺冷态 `max_rss <= 150 MB -> 30–50 MB`）& `Stage 4`**：
    - 拆分 `execution_genz_facade` 4 个巨型按值变体；消除 `source_graph` 双次构建、并行化 `03_infer`/`05a_facts`、按模块/SCC 流式释放 Arena；完成后收口 `Stage 4`（`S4-A1/A2/B1/C3 std:json/D4`），清空 `docs/todos_diagnosis.md` 后进入 `docs/todos_self_hosted.md`。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`。
