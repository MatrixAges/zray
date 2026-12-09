# Wave 218 归档：P0 Step A 试点 2a —— 解构字段级 `Role.part` 投影跟踪

- **基线提交**：`master@bfb851ae3`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 1（Step A 试点 2a）** —— 在唯一性分析站点跟踪阶段对 `StatementKind.Destructure` 实施按字段/元组索引精确投影（`Role.part`），消除整对象 `Role.use` 导致的解构与未解构兄弟字段伪共享，全纯 ZX/RX 实现（`PROD_ZIG = 0`）。

## 1. 改动摘要

1. **按字段级 `Role.part` 跟踪解构来源（`packages/genz/src/analysis/uniqueness/`）**：
    - 在 [order/model.zx](../../../packages/genz/src/analysis/uniqueness/order/model.zx) 新增 `Role.part`。
    - 将 [order/statement.zx](../../../packages/genz/src/analysis/uniqueness/order/statement.zx) 中 `StatementKind.Destructure` 整体源表达式边从全槽位粗粒度 `Role.use` 改为 `Role.evaluation`。
    - 在 [order/walk.zx](../../../packages/genz/src/analysis/uniqueness/order/walk.zx) 的 `step.update_index`（`Definition.Part`）处为每个实际绑定符号发射带 `symbol` 索引的 `Role.part` 边。
    - 经 [sites/model.zx](../../../packages/genz/src/analysis/uniqueness/sites/model.zx) 与 [function/prepare/build.rx](../../../packages/genz/src/analysis/uniqueness/function/prepare/build.rx) 传入 `def_index`；重构 [sites/projection_range.zx](../../../packages/genz/src/analysis/uniqueness/sites/projection_range.zx)（接受 `member: u64` 与越界保护）并在 [sites/step.zx](../../../packages/genz/src/analysis/uniqueness/sites/step.zx) 统一处理 `Role.bind || Role.part`（按 `def_index` 投影 `[lo..hi]` + `delta` 跟进 `references[symbol]`）与 `push_proj || push_opt`。
2. **解构 Move/Detach 与声音性回归测试（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 新增 4 组运行期 + 生成代码测试：局部解构后分别就地 `push` 解构字段与源对象兄弟字段免 `zx_weaken_`/`.cap = 0`；`last-use` 解构配合对象展开覆盖免弱化；`const { a } = s` 与后续 `s.a.reverse()` 并存读取时正确退化拷贝保护原始内容；循环捕获解构字段跨轮迭代不被写穿。

## 2. 量化结果与门禁验收（对照 `w217-stage2`）

- **`w218-stage2` 产物与不动点**：`11,470,000 B`（`10.94 MB`，`__TEXT = 11,267,881 B`）；按位自编译不动点 `sha256(w218-stage2) == sha256(w218-stage3) == 99401be98b007c4848f2756f30c37d2a3711802b7d91f41a5c59840cdb069815`，已晋升为 line 1 `stage0`。
- **实际消除效果**：精准消除了自举代码中的解构级 `zx_weaken_` / `.cap = 0`（如 `main` 中 `part_0/zxc_module_53fdf10f8b69e9a6.zig` 从 43 行缩至 27 行），同时显露出当前自举代码剩余的 `1,633` 处 `zx_weaken` 调用与 `7,426` 处内联 `.cap = 0` 主要来源于对象展开 `{ ...s, ... }` 与 RX `.omit([...])`（作为下一波试点 2b 目标）。
- **性能与内存**：`smoke_stage1.py` `6.16–6.49s / 237–246 MB / 10.94 MB`（`verify_tier1` `[2/12]` `6.48s / 237 MB`）；`manifests/execution.json` `7.56s / 354.5 MiB`（`cur_rss=+230 MB`，`03e` 瞬态多 1 个 16MB 页，`06b` `202 MB / 1290ms`）；`calc.zx` `B1` `1.43s / 310.9 MiB`、缓存填充 `0.01s / 17.4 MiB`、热重编 `0.00s / 11.8 MiB`（`167,272 B`，输出 `42`）。
- **回归矩阵与门禁**：`test-ownership-contracts`（含 4 项新测试）、`test-{loop-string-copy,midend-opt,map-set,module-generation}`、`verify_tier1.py` `[1/12]`–`[8/12]` 全绿、`[9/12]` Batch A `826/830`（仅基线既有 `test-rx-task-output` 32/36）、Batch B（`test-reduce-floating`、`test-filter-traces`、`test-map-traces`）、CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1) 全绿；`REPO_RULES=PASS`、`AUDIT=PASS`。
