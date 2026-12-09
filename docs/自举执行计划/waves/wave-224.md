# Wave 224 归档：P0 Step A 试点 2e-3 —— `borrow_uses` 分支与提前返回互斥判断放行（`sites/exclusive.zx`）及实测借用回归夹具

- **基线提交**：`master@111ff8dfc`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 1（Step A 试点 2e-3）** —— 解除 [exclusive.zx](../../../packages/genz/src/analysis/uniqueness/sites/exclusive.zx) 对已完成 `borrow_uses` 观测位点（`sites.edge[...] >= edge_count`）的一刀切互斥阻断，使其复用保留在 `sites.region` / `sites.arms` / `sites.top` 上的 [apart.zx](../../../packages/genz/src/analysis/uniqueness/order/apart.zx) 分支与提前返回互斥判定；零 hand-written Zig 改动。

## 1. 改动摘要

1. **`exclusive.zx` 放行 `borrow_uses` 观测位点的分支互斥判定（零 Zig 改动）**：
    - [packages/genz/src/analysis/uniqueness/sites/exclusive.zx](../../../packages/genz/src/analysis/uniqueness/sites/exclusive.zx)：移除 `marked`（`sites.edge[left/right] >= in.query.plan.edge_count`）直接 `return false` 的过早保守分支。由于 [publish.zx](../../../packages/genz/src/analysis/uniqueness/sites/publish.zx) 写入 `borrow_uses` 标记时完整保留原借用位点的 `region`、`arms` 与 `top`，且 [completion.zx](../../../packages/genz/src/analysis/uniqueness/sites/borrow_uses/completion.zx)、[observes.zx](../../../packages/genz/src/analysis/uniqueness/sites/borrow_uses/observes.zx) 与 [before.zx](../../../packages/genz/src/analysis/uniqueness/sites/before.zx) 已强制约束同一重复上下文内的观察生命周期与 `finish[boundary] <= time[consumer]`，保留 `apart.zx` 的 `fork`/`arm` 与 `left_returns`/`right_returns` 互斥检查可在保证声音性的同时消除跨分支与提前返回后的伪共享弱化。
2. **实编译与零逃生回归测试（[lifetimes/](../../../packages/test/tests/ownership/lifetimes/) + [returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 在真实经由 `zxc --out` 编译执行并计数的 `test-loan-lifetime-prototype` 套件新增 [read_branch_disjoint.zx](../../../packages/test/tests/ownership/lifetimes/fixtures/read_branch_disjoint.zx)（跨 `if/else` 互斥分支一侧借用只读视图、另一侧原地 `reverse()`）与 [read_branch_early.zx](../../../packages/test/tests/ownership/lifetimes/fixtures/read_branch_early.zx)（提前返回分支借用只读视图与后续分支原地 `reverse()`），接入 [ownership_lifetimes.zig](../../../packages/test/build/ownership_lifetimes.zig) 与 [read_test.zig](../../../packages/test/tests/ownership/lifetimes/read_test.zig) 验证精确运行时结果、`std.testing.FailingAllocator` 仅 `1` 次 `64 B` 分配及生成 Zig 零 `zx_weaken_` / `.cap = 0`。
    - 在 [returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig) 末尾补充 5 组 `borrow_uses` 分支互斥/提前返回/同臂声音性用例（修正入参命名为 `in: Input`）。

## 2. 量化结果与门禁验收（对照 `w223-stage2` 同口径）

- **`w224-stage2` 产物与不动点**：`11,322,240 B`（**`10.80 MB`**，**`__TEXT = 11,113,777 B`**，**`-9,648 B` vs Wave 223**）；清缓存按位自编译不动点 `sha256(w224-stage2) == sha256(w224-stage3) == c09cbc5eb4678a223d736236c8ff6a3f776870b15d2887a9dfcefce688ec34f4`，已晋升为 `.zig-cache/.cleanup-keep` 第 1 行默认 `stage0`。
- **`zx_weaken_` 与 `.cap = 0` 削减（`w223-stage2 -> w224-stage1`，全出现次数 & 大括号精确口径）**：
    - **`main.json`**：`zx_weaken_` `678 -> 678 (+0)`、总 `.cap = 0` `5,546 -> 5,546 (+0)`、`inline .cap = 0` `1,291 -> 1,291 (+0)`（仅 `exclusive.zx` 自身模块 `cb8b0cbb92c4d960.zig` 变更）。
    - **`execution.json`**：`zx_weaken_` **`655 -> 646`（`-9`）**、**总 `.cap = 0` `3,854 -> 3,724`（`-130`）**、`inline .cap = 0` `831 -> 829 (-2)`；其中 `zxc_module_05f924ff592ae6b1.zig` 从 `416L` 降至 `144L`（`zx_weaken_` `7 -> 0`、`.cap = 0` `122 -> 0`），`zxc_module_3e934658e498918b.zig` 削减辅助函数 `flags`/`value_functions` `.cap = 0` `19 -> 15 (-4)`，`zxc_module_cdba4000f5906a88.zig` 归零（`2 -> 0` / `2 -> 0`），`zxc_module_c0a1844a14beb3f4.zig` `.cap = 0` `2 -> 0 (-2)`。
- **性能与内存**：
    - `smoke_stage1.py`：`w224-stage1` `7.24s / 248 MB / 10.80 MB`、**`w224-stage2` `6.27s / 243 MB / 10.80 MB`**（`-0.55s` vs `w223-stage2`），`verify_tier1` `[2/12]` `6.67s / 244 MB`。
    - `/usr/bin/time -l` 冷运行：`main.json` **`6.03s / 241.5 MiB`**（`peak footprint 233.8 MiB`，`infer 1,818 ms`，`-0.39s`）；`execution.json` **`7.31s / 334.0 MiB`**（`peak footprint 329.6 MiB`，`infer 2,449 ms`，`-0.52s`）。
    - `calc.zx`（`--mode app --optimize small`）：`B1` 冷（`--no-cache` + 空 `ZIG_GLOBAL_CACHE_DIR`）**`1.35s / 309.9 MiB`**（`166,248 B`，输出 `'42'`）、暖填充 **`0.63s / 163.0 MiB`**、热复用 **`0.00s / 10.1 MiB`**（`peak 3.6 MiB`）。
- **回归矩阵、诊断发现与门禁**：
    - `test-loan-lifetime-prototype`：**`74/74` 步骤全绿，`10/10` Zig 用例 + `6/6` Node 模型用例全绿**（`read_branch_disjoint.zig` 与 `read_branch_early.zig` 生成零 `zx_weaken_` / 零 `.cap = 0`、实测 `1/64 B` 单次分配）；`test-{loop-string-copy,map-set,module-generation}` `51/51` 全绿；`verify_tier1.py` `[1/12]`–`[8/12]` 全绿、Batch A `826/830`（仅基线既有 `test-rx-task-output` 32/36）；Batch B（`test-reduce-floating` 381、`test-filter-traces`、`test-map-traces`）与 CLI `store_paths_test.ts` (`16/16`) & `watch_test.ts` (`1/1`) 全绿；`REPO_RULES=PASS`、`AUDIT=PASS`。
    - **重要测试基建发现（留待专项修复）**：[consolidate.zig](../../../packages/test/build/consolidate.zig) `addConsolidatedTest` 使用 `comptime { _ = @import("s{d}"); }` 未调用 `std.testing.refAllDecls`，导致 `compiler-core-tests` 与 `incremental-tests` 实际执行 `0` 用例（`All 0 tests passed.`）；临时独立接线验证 [returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig) 为 `53/92`（其中 `loans/` 与 `reduce/` 等 `53` 项全过，`24` 项卡 `runEmittedModulesTest` 缺失 `application`/`zxc_abi` 模块参数、`11` 项为 `(_: Input)` 参数名诊断、`4` 项旧语法漂移）。本波已保持 `build.zig` 原状并将其登记为 `HANDOFF.md` 优先跟进项；同时确认 `3e934658` / `da85d4b1` / `95b27148` 剩余弱化来自将 `(in).*`（`Role.initial`）装入 `qualified_*` 包装结构体，纳入 Wave 225 主攻方向。
