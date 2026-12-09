# Wave 225 归档：P0 Step A 试点 2d-2 —— 只读 `Iteration` 初值跨层传递（`guard_iterations.zx`）、内部闭环时序（`before.zx`）及 `test-ownership-contracts` 全 92 项真编实跑恢复

- **基线提交**：`master@4acc397ec`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 1（Step A 试点 2d-2）+ 所有权契约回归防火墙恢复** —— 在纯 RX/ZX 侧闭环补全两处循环生命周期分析缺口（零 hand-written Zig 改动），并将长期因 `consolidate.zig` 空跑（`All 0 tests passed.`）失灵的 `test-ownership-contracts` 全部 `92` 项契约/代码生成/运行时测试恢复为 100% 真编实跑通过。

## 1. 改动摘要

1. **`Iteration` 初值只读传递（[sites/model.zx](../../../packages/genz/src/analysis/uniqueness/sites/model.zx)、[sites/build.rx](../../../packages/genz/src/analysis/uniqueness/sites/build.rx)、[retain.zx](../../../packages/genz/src/analysis/uniqueness/function/prepare/retain.zx)、[guard_iterations.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/guard_iterations.zx)）**：
    - 将 `sites/iteration_effects.zx` 计算的只读循环槽位摘要 `iterations: IterationEffects` 纳入 `Sites.Facts` 并在 `function/prepare/retain.zx` 中持久保留。
    - 在 `function/transfer/guard_iterations.zx` 对每个 `ExpressionKind.Iteration` 节点同步传播 `initial_node` 对应只读槽位（`iterations.readonly[...] == true`）的 transfer 位，彻底消除内嵌只读 `loop` 初值结构体（如 `loop_seed_8`）上残余的 `.cap = 0`（如 `((qualified_10).items).cap = 0`）。
2. **`before.zx` 内部闭合观察时序（[sites/before.zx](../../../packages/genz/src/analysis/uniqueness/sites/before.zx)）**：
    - 在 `extended`（`Role.initial` / `borrow_uses`）判定路径中，补充支持完全落在外部消费者节点区间内且严格早于消费者结果产出的观察边界（`nodes.time[consumer] < seen && nodes.finish[boundary] < nodes.finish[consumer]`），消除外层 `loop.next` 返回 `state` Carry-out 时对内部提前结束只读子循环的误弱化（如 `((qualified_25).acc).cap = 0`）。
3. **恢复 `test-ownership-contracts` 独立真编实跑（[packages/test/build.zig](../../../packages/test/build.zig)、[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 将 `test-ownership-contracts` 从空跑 0 用例的 `compiler-core-tests` 拆出独立接线为 `ownership-contracts` 测试可执行文件（保留其他包 `consolidate.zig` 问题继续跟踪）。
    - 升级 `runEmittedModulesWithNativeTest`：为测试驱动 `callValue` 包装局部 `ArenaAllocator` 修复 `SafeAllocator` 误报泄漏（`23` 项），为 `bundle.entry` 与全部 `bundle.modules`（`zxc_module_<hash>`）生成拓扑 `--dep`/`-M` 模块图（`8` 项），并修复 `in.filter` 元组解构、无环模块互调测试结构、类型模块 `Input`/`Output` 签名、`u8`/`u64` 类型对齐及 `binary slice equality` `string == string` 切片比较，同时在 `expectNoWeakenInEntry` 增加 `errdefer` 完整源码诊断。

## 2. 量化结果与门禁验收（对照 `w224-stage2` 同口径）

- **`w225-stage2` 产物与不动点**：`11,305,824 B`（**`10.78 MB`**，**`-16,416 B`**；**`__TEXT = 11,102,657 B`**，**`-11,120 B`**）；清缓存按位自编译不动点 `sha256(w225-stage2) == sha256(w225-stage3) == a23b239c17144b7509396b89de2d5a5436c88950fb57d4d9177ec5f28cd6a0f5`，已晋升为 `.zig-cache/.cleanup-keep` 第 1 行默认 `stage0`。
- **`zx_weaken_` 与 `.cap = 0` 削减（`w224-stage2 -> w225-stage1`，全出现次数 & 大括号精确口径）**：
    - **`main.json`**：`zx_weaken_` **`678 -> 601`（`-77`）**、**总 `.cap = 0` `5,549 -> 5,056`（`-493`）**、**`inline .cap = 0` `1,294 -> 1,229`（`-65`）**；多个模块完全归零（`09b1ba67` `9->0`/`99->0`、`b091ee69` `4->0`/`54->0`、`bab00491` `4->0`/`40->0`、`14e0bcb3` `2->0`/`21->0`、`86a3b1ab` `7->0`/`18->0`、`02713823` `126->63`）。
    - **`execution.json`**：`zx_weaken_` **`646 -> 602`（`-44`）**、**总 `.cap = 0` `3,724 -> 3,562`（`-162`）**、**`inline .cap = 0` `829 -> 800`（`-29`）**；`86a3b1ab`/`32efdc50`/`3b6d8306`/`cee88a41`/`08b49e7f`/`6d65e750` 全清零。
    - **`main + execution` 合计**：`zx_weaken_` **`-121`**、**总 `.cap = 0` `-655`**、**`inline .cap = 0` `-94`**。
- **性能与内存**：
    - `smoke_stage1.py`：`w225-stage1` `7.43s / 241 MB / 10.80 MB`、**`w225-stage2` `6.33s / 240 MB / 10.78 MB`**（`-3 MB` RSS），`verify_tier1` `[2/12]` `6.78s / 240 MB / 10.78 MB`（`STAGE1_SMOKE=PASS`）。
    - `/usr/bin/time -l` 冷运行：`main.json` **`6.07s / 246.4 MiB`**（`peak footprint 240.3 MiB`，`infer 1,820 ms`）；`execution.json` **`7.33s / 334.2 MiB`**（`peak footprint 329.8 MiB`，`infer 2,430 ms`）。
    - `calc.zx`（`--mode app --optimize small`）：`B1` 冷（`--no-cache` + 空 `ZIG_GLOBAL_CACHE_DIR`）**`1.35s / 311.1 MiB`**（`166,248 B`，输出 `'42'`）、暖填充 **`0.62s / 163.1 MiB`**、热复用 **`0.00s / 10.0 MiB`**（`peak 3.6 MiB`）。
- **回归矩阵与门禁**：
    - **`test-ownership-contracts`**：实测运行全部 **`92/92` 通过**（`All 92 tests passed.`，含 `returns_test.zig`、Wave 224 新增 `5` 项 `borrow_uses` 用例、`loans/` 与 `reduce/*` 零跳过）。
    - `test-loan-lifetime-prototype`：**`97/97` 联编步骤、`10/10` Zig 用例 + `6/6` Node 模型全绿**；`verify_tier1.py` `[1/12]`–`[8/12]` 全绿（`test-verification` `8/8` + `31 scenarios`）、Batch A `826/830`（仅基线既有 `test-rx-task-output` 32/36）；Batch B（`test-reduce-floating` 381+362、`test-filter-traces`、`test-map-traces`）与 CLI `store_paths_test.ts` (`16/16`) & `watch_test.ts` (`1/1`) 全绿；`REPO_RULES=PASS`、`AUDIT=PASS`。
