# Wave 219 归档：P0 Step A 试点 2b —— 纯并发外部函数与最大不动点递归 `return_only` 传播

- **基线提交**：`master@f9611678e`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 1（Step A 试点 2b）** —— 修复 [return_only.zx](../../../packages/genz/src/analysis/uniqueness/return_only.zx) 对 `std:integer.*` / `std:bytes.*` 等纯 `concurrent` 外部函数与自递归/互递归函数的保守拒绝（全纯 ZX/RX 实现，`PROD_ZIG = 0`，零受保护目录改动）。

## 1. 改动摘要

1. **纯值与扁平集合类型判定（[return_only_types.zx](../../../packages/genz/src/analysis/uniqueness/return_only_types.zx)、[return_only_children.zx](../../../packages/genz/src/analysis/uniqueness/return_only_children.zx)）**：
    - 按 `TypeTable` 拓扑序单趟线性计算每个类型的 `pure_value`（仅 `Scalar`/`ErrorSet`/`Enumeration` 及其 `Optional`/`List`/`Object`/`Tuple` 闭包，排除 `NativeReference`/`Task`/`TaggedUnion`/`Map`/`Set`）与 `nested_collection`。
    - 参照 `slots/sum.zx` 将子字段/元组归约抽离为独立只读函数 `return_only_children.zx`，彻底消除初版内联嵌套循环捕获 `pure_value`/`nested_collection` 导致的每类型全量拷贝（将 `smoke_stage1.py` 峰值 RSS 从 `502 MB` 直接压回 `239–243 MB`）。
2. **纯 `concurrent` 外部函数准入与最大不动点传播（[return_only.zx](../../../packages/genz/src/analysis/uniqueness/return_only.zx)、[basis.rx](../../../packages/genz/src/analysis/facts/workflow/basis.rx)）**：
    - 外部函数满足无 `<Store>`、`concurrent && !io && !process`、入出参均 `pure_value` 且若双方均含列表槽位则满足非嵌套集合（匹配 `flow/initial/row.zx` 单层扁平列表 `held` 模型）即标记 `return_only = true`。
    - 本地无 `<Store>` 且无 `Parallel` 的函数以悲观收缩最大不动点（`self_function: index, limit: total`）迭代收敛，安全放行自递归、互递归及前向次序的纯函数。
3. **声音性与零弱化测试（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 扩充 `runEmittedModulesWithNativeTest` 支持原生 `concurrent` 外部宿主测试，并新增 4 组测试：自递归纯只读免 `zx_weaken`、互递归纯只读免 `zx_weaken`、递归返回切片并发修改不写穿原列表、纯 `concurrent` 外部函数（`widenU32` + `bytesEquals` 免弱化，及 `bytesSlice` 别名与 `reverse()` 并发修改声音性）。

## 2. 量化结果与门禁验收（对照 `w218-stage2`）

- **`w219-stage2` 产物与不动点**：`11,470,000 B`（`10.94 MB`，`__TEXT = 11,267,713 B`，`-168 B`）；清缓存按位自编译不动点 `sha256(w219-stage2) == sha256(w219-stage3) == fc0b234105a1c8fb1c47726bec82cfd902a829fa8599fba257ce13a24c5016ae`，已晋升为 `.zig-cache/.cleanup-keep` 第 1 行默认 `stage0`。
- **`zx_weaken` 与 `.cap = 0` 削减（`main + execution`）**：
    - `inline .cap = 0`：**`5,965 -> 4,562`**（**`-1,403` / `-23.5%`**；`main` `3,904 -> 3,044`，`execution` `2,061 -> 1,518`）。
    - 总 `.cap = 0` 语句：`27,244 -> 24,595`（`-2,649` / `-9.7%`）；`zx_weaken_` 调用：`1,631 -> 1,523`（`-108` / `-6.6%`）；`fn zx_weaken_` 定义：`1,283 -> 1,191`（`-92` / `-7.2%`）；生成 `.zig` `-4,699 L` / `-153.6 KB`。
- **性能与内存**：
    - `smoke_stage1.py`：`w219-stage1` `7.34s / 243 MB`、`w219-stage2` `6.58s / 239 MB`（`verify_tier1` `[2/12]` `6.60s / 242 MB` vs `w218-stage2` `244–247 MB`，**`-5 MB` RSS**）。
    - `manifests/execution.json` 冷跑：`7.50s / 337.6 MiB`（`peak footprint 333.3 MiB`，vs `w218-stage2` `7.56s / 354.5 MiB`）。
    - `calc.zx`（`--mode app --optimize small`）：`B1` `0.67s / 236.1 MiB`、缓存填充 `0.60s / 162.6 MiB`、热复用 `0.01s / 9.6 MiB`（产物 **`166,248 B`**，`-1,024 B`，输出 `'42'`）。
- **回归矩阵与门禁**：`test-ownership-contracts`（含 4 项新测试）、`test-{loop-string-copy,midend-opt,map-set,module-generation}`、`verify_tier1.py` `[1/12]`–`[8/12]` 全绿、`[9/12]` Batch A `826/830`（仅基线既有 `test-rx-task-output` 32/36）、Batch B（`test-reduce-floating` 381+362/`test-filter-traces`/`test-map-traces`）、CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1) 全绿；`REPO_RULES=PASS`、`AUDIT=PASS`。
