# Wave 220 归档：P0 Step A 试点 2c —— 消除只读与已裁剪借用循环字段的冗余弱化

- **基线提交**：`master@8c1f9d050`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 1（Step A 试点 2c）** —— 消除 `iteration/fields/ownership/field_slots.zx` 在 `origin == null` 时无条件传 `max_u32` 对全部含列表只读借用循环字段触发的整字段拷贝与 `zx_weaken` / `.cap = 0`（全纯 ZX/RX 实现，`PROD_ZIG = 0`，零受保护目录改动）。

## 1. 改动摘要

1. **循环条件非只读消费护栏（[guard_iterations.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/guard_iterations.zx)、[transfer/build.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/build.zx)、[plan/model.zx](../../../packages/genz/src/analysis/uniqueness/function/plan/model.zx)、[plan/visit.rx](../../../packages/genz/src/analysis/uniqueness/function/plan/visit.rx)、[plan/finish.rx](../../../packages/genz/src/analysis/uniqueness/function/plan/finish.rx)）**：
    - 将 `repeated` 传入 `transfer/build.zx`，在函数结束前对每个 `ExpressionKind.Iteration` 检查 `while` 条件参数 `cond_sym` 对应槽位：若 `cond_sym` 并非 `Usage.Observed`（例如在 `while` 条件内发生写操作/逃逸/别名），自动清除 `transfers[body]` 对应位，避免只靠 `body` 转移掩码误判为全程只读。
2. **只读借用与初值已裁剪字段精准免弱化（[borrowed_needed.zx](../../../packages/genz/src/analysis/iteration/fields/ownership/borrowed_needed.zx)、[field_slots.zx](../../../packages/genz/src/analysis/iteration/fields/ownership/field_slots.zx)、[read.zx](../../../packages/genz/src/analysis/iteration/fields/ownership/read.zx)、[ownership/model.zx](../../../packages/genz/src/analysis/iteration/fields/ownership/model.zx)、[ownership/build.rx](../../../packages/genz/src/analysis/iteration/fields/ownership/build.rx)、[emission_model.zx](../../../packages/genz/src/analysis/iteration/workflow/execute/emission_model.zx)、[emit_update.rx](../../../packages/genz/src/analysis/iteration/workflow/execute/emit_update.rx)、[emit.rx](../../../packages/genz/src/analysis/iteration/workflow/execute/emit.rx)、[assignment_value.rx](../../../packages/genz/src/analysis/iteration/workflow/execute/assignment_value.rx)、[rebuild_field_value.rx](../../../packages/genz/src/analysis/iteration/workflow/execute/rebuild_field_value.rx)、[restore_emit.zx](../../../packages/genz/src/analysis/iteration/workflow/execute/continuation/restore_emit.zx)）**：
    - 在循环入口向 `bind_field_value` / `fields/ownership/build` 传入 `body`、`initial` 与 `initial_clipped`（`$in.initial_plan.storage == Initial.Storage.Clip`）。
    - [field_slots.zx](../../../packages/genz/src/analysis/iteration/fields/ownership/field_slots.zx) 始终按真实扁平槽位偏移推进 `slot = state.offset`；对 `origin == null` 的借用字段交由 [borrowed_needed.zx](../../../packages/genz/src/analysis/iteration/fields/ownership/borrowed_needed.zx) 按槽判定：若 `eligible(body, slot)`（循环体及 `while` 均纯只读不逃逸）或 `initial_clipped && !eligible(initial, slot)`（初值已按 `Storage.Clip` 置 `.cap = 0`），直接跳过生成结构体复制与 `zx_weaken`。
    - 保留 `assignment_value.rx` 尾回边 `origin = $in.body` 路径不变。
3. **声音性与零弱化回归测试（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 新增 5 组生成代码 + 运行期测试：纯只读借用循环字段免 `zx_weaken`/`.cap = 0`；借用循环字段在 `next` 内传给 `return_only` 辅助函数免弱化；`next` 内 `st.xs.reverse()` 跨迭代不写穿原列表；借用字段别名赋给可变状态字段（1 轮与 2 轮循环）在循环后 `reverse()` 下保持隔离；`while` 条件内 `reverse()` 修改借用字段跨迭代声音性。

## 2. 量化结果与门禁验收（对照 `w219-stage2`）

- **`w220-stage2` 产物与不动点**：`11,420,752 B`（**`10.89 MB`**，`-48.1 KB`；**`__TEXT = 11,208,921 B`**，**`-57.4 KB`**）；清缓存按位自编译不动点 `sha256(w220-stage2) == sha256(w220-stage3) == 0a7e13172cf876ecc4142b8b6ec771664f36a13af0aa22b099beec6239b589bb`，已晋升为 `.zig-cache/.cleanup-keep` 第 1 行默认 `stage0`。
- **`zx_weaken` 与 `.cap = 0` 削减（`main + execution`）**：
    - `inline .cap = 0`：**`4,562 -> 3,570`**（**`-992` / `-21.7%`**；`main` `3,044 -> 2,340`，`execution` `1,518 -> 1,230`）。
    - 总 `.cap = 0` 语句：`24,595 -> 22,221`（`-2,374` / `-9.7%`）；`zx_weaken_` 调用：**`1,523 -> 1,302`（`-221` / `-14.5%`）**；`fn zx_weaken_` 定义：**`1,191 -> 983`（`-208` / `-17.5%`）**；生成 `.zig` `-9,323 L` / `-397.2 KB`。
- **性能与内存**：
    - `smoke_stage1.py`：`w220-stage1` `7.21s / 242 MB`、`w220-stage2` **`6.32s / 244 MB / 10.89 MB`**（`verify_tier1` `[2/12]` **`6.28s / 244 MB`**, `infer 2,044 -> 1,850–1,852 ms` **`-9.5%`**）。
    - `manifests/execution.json` 冷跑：**`7.20s`**（较 `w219` `7.50s` 再提速 **`-0.30s`**, `infer 2,762 -> 2,456 ms` **`-11.1%`**）/ `340.2 MiB`（`peak footprint 335.8 MiB`）。
    - `calc.zx`（`--mode app --optimize small`）：`B1` `1.20s / 236.9 MiB`、缓存填充 `0.61s / 163.0 MiB`、热复用 `0.01s / 9.7 MiB`（`166,248 B`，输出 `'42'`）。
- **回归矩阵与门禁**：`test-ownership-contracts`（含 5 项新测试）、`test-{loop-string-copy,midend-opt,map-set,module-generation}`、`verify_tier1.py` `[1/12]`–`[8/12]` 全绿、`[9/12]` Batch A `826/830`（仅基线既有 `test-rx-task-output` 32/36）、Batch B（`test-reduce-floating` 381+362/`test-filter-traces` 42/`test-map-traces`）、CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1) 全绿；`REPO_RULES=PASS`、`AUDIT=PASS`。
