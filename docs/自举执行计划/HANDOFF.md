# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** Part 4，余 `Phase B2` 达标收口、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 3 Tier 1 `stage1` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap`：**`wall = 8.05s` / `max_rss = 461 MB`（较 `477 MB` -16 MB，较 `562 MB` -101 MB） / `bin = 11.20 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1`（空 `out+cache`）：`6.66s real`、`28.72s user`、`2.80s sys`、**`max_rss = 441 MB`（`462,438,400 B`，`peak memory footprint = 457,786,760 B`，较 `475 MB` `-34 MB`）**；`06_types_done` 已降至 **`+171 MB`**（`04..09` 后端峰值不再超过 `272 MB`），全编译唯一第一峰值现位于 **`03e_compile_done`（`+272 MB -> +441 MB -> +198 MB`）**。
    - 全 5 清单（`collections`、`growth`、`host`、`execution`、`main`）冷编译、`packages/compiler` 单测与 7 套 `packages/test` 目标套全绿。

## 2. 本波已完结项（`100x Phase B2` Part 3）

1. **`AbiDefinitions` `373 MB -> 19 MB` COW 风暴消除**：
    - `packages/genz/src/analysis/types/state/tuple.zx` 与 `packages/genz/src/analysis/types/state/construct/aggregate.zx` 去掉 `values`/`views` 经只读 ABI 结构体的回传与覆写（`state/tuple.zx` 仅返回 `u32[]`），生成 `zxc_module_595e6820da3cb28f.zig` 中 `.cap = 0` 与 `zx_weaken_*` 清零，`abi_scratch` 容量由 `373 MB` 降至 `19 MB`（`19.6x`），`06a0_abi_defs_done` `cur_rss` 由 `+469 MB` 降至 `+181 MB`（`-288 MB`，耗时减半 `32ms -> 16ms`）。
2. **首新类型 `TypeTable` 双拷贝消除**：
    - `packages/compiler/src/rx/analysis/flow_compile.zig` 与 `packages/compiler/src/zx/analysis/expression.zig` 修复 `type_storage` 初始空表导致 `.rx` 模块首次新增类型时复制两遍 `8,000+` 行 `TypeTable` 的问题。
3. **短生命周期分析 Arena 改用 `page_allocator`**：
    - `packages/compiler/src/zx/ownership/check.zig` 与 `packages/compiler/src/zx/analysis/semantic/merging/commit.zig` 的短生命周期临时 Arena 改为 `std.heap.page_allocator`，释放时立即向内核退页。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 4 -> `Phase C1+C2`）

1. **专攻当前唯一第一峰值 `03e_compile_done`（`+272 MB -> +441 MB -> +198 MB`，单文件 `zx_scratch` 高达 `87 MB`）**：
    - 本波 `ahead.zig` 探针已确认并行 `Zx.analyze` 期间 `zx_scratch` 在 `host.analyze` 内按单模块吞吐爆涨：`genz/analysis/store/epoch/promote.zx` **`87 MB`**、`tarjan.zx` / `reader.zx` / `emit_fns.zx` **`58 MB`**、`emit_types.zx` **`46 MB`**、`bisimulate_object.zx` / `roots.zx` / `values.zx` **`39 MB`**（`promote.zx` 仅 ~60 行 `.zx`）。
    - 先用 `AllocProbe` 精确定位 `host.analyze`（`promote.zx`）内消耗 `87 MB` `zx_scratch` 的具体函数/结构，并同步治理 `packages/compiler/src/zx/ownership/ir/references.zx` 在全模块每轮重扫 `8,000+` 类型的 $O(M \cdot T)$ 热循环，目标将冷态 `main.json` `max_rss` 压至 `<= 300 MB`。
2. **后续主线（按前置顺序推进）**：`Phase B2` 达标收口 -> `Phase C1+C2`（内容寻址模块级二进制缓存 + 冷/热 Honest Floor 证明）-> `S4-A2b` -> `S4-B1` -> `S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/child_process/allocation.zig` 与 `fs/metadata_test.zig` 在完整 `test-standard-resources` 中预存编译失败（留待 `S4-D4` 清零）。
