# Wave 221 归档：P0 Step A 试点 2d —— `Iteration` 初值只读不逃逸槽位精确借用分析

- **基线提交**：`master@7d70d4961`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 1（Step A 试点 2d）** —— 将 `ExpressionKind.Iteration` 初值边从粗粒度整对象 `Role.use` 细化为按槽求值的 `Role.initial`（`IterationEffects`），消除只读且不经 `iter` 结果逃逸的循环初值槽位在入口（`loop_init_state`）与后续返回/展开中的伪共享（全纯 ZX/RX 实现，`PROD_ZIG = 0`，零受保护目录改动）。

## 1. 改动摘要

1. **区分 `Iteration` 初值边角色 `Role.initial`（[order/model.zx](../../../packages/genz/src/analysis/uniqueness/order/model.zx)、[order/expression/control.zx](../../../packages/genz/src/analysis/uniqueness/order/expression/control.zx)）**：
    - 在 `Role` 枚举中新增 `initial`（紧随 `argument` 之后），并将 `ExpressionKind.Iteration` 初值操作数边从 `Role.use` 改为 `Role.initial`（保留 `repetition.zx` 中 `next -> iter` 为 `Role.use`、`cond -> iter` 为 `Role.observe`）。
2. **自底向上按槽计算 `IterationEffects`（[sites/model.zx](../../../packages/genz/src/analysis/uniqueness/sites/model.zx)、[iteration_site_consumes.zx](../../../packages/genz/src/analysis/uniqueness/sites/iteration_site_consumes.zx)、[iteration_slot_readonly.zx](../../../packages/genz/src/analysis/uniqueness/sites/iteration_slot_readonly.zx)、[iteration_effects.zx](../../../packages/genz/src/analysis/uniqueness/sites/iteration_effects.zx)）**：
    - [iteration_effects.zx](../../../packages/genz/src/analysis/uniqueness/sites/iteration_effects.zx) 收集可达 `ExpressionKind.Iteration` 并按 `nodes.finish` 升序排列（内层循环先于外层循环），以单层扁平状态机逐槽调用 [iteration_slot_readonly.zx](../../../packages/genz/src/analysis/uniqueness/sites/iteration_slot_readonly.zx)（避免嵌套 `loop` 捕获状态产生 O(N²) 拷贝与 RSS 抬升）：
        1. `iter` 结果对该槽位无任何落点（借用严格止于 `nodes.finish[iter]`）；
        2. `cond_sym` 对该槽位全为非消费只读引用；
        3. `param_sym` 对该槽位除原位自回传（`parent == iter && role == Role.use && delta == 0`）外全为非消费只读引用；其中嵌套内层 `Role.initial` 经 [iteration_site_consumes.zx](../../../packages/genz/src/analysis/uniqueness/sites/iteration_site_consumes.zx) 查询已提交的内层 `readonly` 摘要。
3. **接入站点分类与跨循环别名冲突守卫（[sites/build.rx](../../../packages/genz/src/analysis/uniqueness/sites/build.rx)、[classify.zx](../../../packages/genz/src/analysis/uniqueness/sites/classify.zx)、[consumes.zx](../../../packages/genz/src/analysis/uniqueness/sites/consumes.zx)、[role.zx](../../../packages/genz/src/analysis/uniqueness/sites/role.zx)、[before.zx](../../../packages/genz/src/analysis/uniqueness/sites/before.zx)）**：
    - `sites/build.rx` 在 `<Task name="plan">` 后产出 `iterations` 传入 `classify.zx`，单点快路径与多点一致性判定与 `Role.argument` 同等按槽分流。
    - [role.zx](../../../packages/genz/src/analysis/uniqueness/sites/role.zx) 对 `Role.initial` 按 `slot + delta` 查表解析为 `Role.observe` 或 `Role.use`。
    - [before.zx](../../../packages/genz/src/analysis/uniqueness/sites/before.zx) 将 `Role.initial` 观测视为延续至 `nodes.finish[iter]` 的长借用，防止同一初值内 `{ b: xs, a: xs }` 等别名读写并发跳过竞争判定。
4. **声音性与零弱化回归测试（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 新增 6 组生成代码 + 运行期测试：循环初值只读字段免 `zx_weaken` 并保留循环后 `xs.reverse()` 独占权；`{ ...in, owners }` 展开返回免弱化（`main + update` 均零 `zx_weaken_` / `.cap = 0`）；嵌套只读内层循环捕获外层累加器免弱化；循环内 `s.xs.reverse()` 修改与循环后原列表读取隔离；同初值对象别名字段 `{ b: xs, a: xs }` 写/读隔离；循环返回只读字段再于循环后 `xs.reverse()` 保持数据隔离。

## 2. 量化结果与门禁验收（对照 `w220-stage2` 同口径）

- **`w221-stage2` 产物与不动点**：`11,404,336 B`（**`10.88 MB`**，`-16,416 B`；**`__TEXT = 11,200,441 B`**，**`-8,480 B`**）；清缓存按位自编译不动点 `sha256(w221-stage2) == sha256(w221-stage3) == d14c4f8833215d3027b6d6e9568672093eaea096b4756f15e2e5d057050ff25c`，已晋升为 `.zig-cache/.cleanup-keep` 第 1 行默认 `stage0`。
- **`zx_weaken` 与 `.cap = 0` 削减（`main + execution` 同脚本同清单对照）**：
    - `zx_weaken_` 调用：**`1,295 -> 1,114`**（**`-181` / `-14.0%`**）；其中 `loop_init` **`233 -> 111`**（**`-122` / `-52.4%`**；`main` `156 -> 69` `-55.8%`，`execution` `77 -> 42` `-45.5%`），连带消除 `return` **`339 -> 299`**（`-40`）与 `call_arg` **`-19`**。
    - `fn zx_weaken_` 定义：**`977 -> 820`**（**`-157` / `-16.1%`**）；`inline .cap = 0`：`4,845 -> 4,350`（**`-495` / `-10.2%`**，其中 `loop_init` `474 -> 153` **`-67.7%`**）；总 `.cap = 0` `22,192 -> 20,797`（**`-1,395` / `-6.3%`**）；生成 `.zig` **`-5,162 L` / `-165,278 B`**（`-161.4 KB`）。
- **性能与内存**：
    - `smoke_stage1.py`：`w221-stage1` `7.04s / 237 MB`、`w221-stage2` **`5.93s / 241 MB / 10.88 MB`**（`verify_tier1` `[2/12]` **`6.33s / 241 MB`**，`infer 1,835–1,842 ms`）。
    - `/usr/bin/time -l` 冷运行（`main.json` / `execution.json`）：`main` **`5.62s / 239.8 MiB`**（`peak footprint 230.9 MiB`）；`execution` **`7.19s / 336.4 MiB`**（`peak footprint 332.0 MiB`）。
    - `calc.zx`（`--mode app --optimize small`）：`B1` 冷（`--no-cache` + 空 `ZIG_GLOBAL_CACHE_DIR`）`1.46s / 313.2 MiB`、暖工具链填充 `0.79s / 247.2 MiB`、热复用 `0.01s / 13.2 MiB`（`184,584 B`，输出 `'42'`）。
- **回归矩阵与门禁**：`test-ownership-contracts`（含 6 项新测试）、`test-{loop-string-copy,midend-opt,map-set,module-generation}`、`verify_tier1.py` `[1/12]`–`[8/12]` 全绿、`[9/12]` Batch A `826/830`（仅基线既有 `test-rx-task-output` 32/36）、Batch B（`test-reduce-floating` 381+362/`test-filter-traces`/`test-map-traces`）、CLI `store_paths_test.ts` (16/16) & `watch_test.ts` (1/1) 全绿；`REPO_RULES=PASS`、`AUDIT=PASS`。
