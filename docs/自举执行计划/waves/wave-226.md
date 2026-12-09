# Wave 226 归档：P0 Step A 试点 2e-4 —— 全 `Observed` 结果借用视图调用免实参弱化（`function/transfer/build.zx`）

- **基线提交**：`master@4da4fe291`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 1（Step A 试点 2e-4）** —— 当 `return_only && !written` 借用视图调用在调用方全部输出槽位均为 `Usage.Observed` 时，在 [function/transfer/build.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/build.zx) 放行其 `!written` 实参槽位的 transfer，消除包裹 `(in).*` 的 `qualified_*` 结构体传给只读视图辅助调用（如 `request`/`boundary`/`3e934658`）时产生的冗余 `zx_weaken_` 与 `.cap = 0`；零 Zig 编译器改动。

## 1. 改动摘要

1. **全 `Observed` 结果借用视图调用放行 transfer（[function/transfer/build.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/build.zx)）**：
    - 在 `matching_slots` 分支内统计 `call_node` 输出槽位区间的 `op_scope.body.facts.usage.states[...]` 是否全部为 `Usage.Observed`（`call_observed`）。
    - 将输入槽位放行条件由 `!held[slot] && !written[slot]` 放宽为 `!written[slot] && (!held[slot] || call_observed)`：若调用结果在调用方仅作只读观察且不发生下游可变借用/逃逸，`held`（`return_only && !written`）输入字段亦不触发 `qualified_*` 参数弱化。
2. **新增端到端编译与声音性回归测试（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 新增 `borrow-view call with purely observed result skips argument weaken`（返回 `203`，断言 `expectNoWeakenInModulesAndEntry`）、`chained borrow-view calls with purely observed final result skip argument weaken`（跨 `view1 -> view2 -> inspect` 链式返回 `203`，断言零弱化）、以及声音性护栏 `borrow-view call whose result is mutated downstream still protects source`（对视图执行 `reverse()` 时保留源切片为 `[1, 2]`，返回 `201`）。

## 2. 量化结果与门禁验收（对照 `w225-stage2` 同口径）

- **`w226-stage2` 产物与不动点**：`11,305,824 B`（**`10.78 MB`**，**`__TEXT = 11,100,913 B`**，**`-1,744 B` vs Wave 225**）；清缓存按位自编译不动点 `sha256(w226-stage2) == sha256(w226-stage3) == fd6cae154b1cec0e7fc2ab9d837b70adc0d01efecc9f660016443664bc2e9fc5`，已晋升为 `.zig-cache/.cleanup-keep` 第 1 行默认 `stage0`。
- **`zx_weaken_` 与 `.cap = 0` 削减（`w225-stage2 -> w226-stage1`，大括号精确口径）**：
    - **`main.json`**：`zx_weaken_` 调用 **`344 -> 340`（`-4`）**、`fn` **`257 -> 253`（`-4`）**、**总 `.cap = 0` `5,056 -> 5,012`（`-44`）**、**`inline .cap = 0` `1,229 -> 1,212`（`-17`）**（`03f3657b` inline `.cap = 0` `50 -> 46`、`44dc81a9` `.cap = 0` `28 -> 14`、`4eb6cb97` `25 -> 15`、`f53a5cf8` 归零）。
    - **`execution.json`**：`zx_weaken_` 调用 **`378 -> 359`（`-19`）**、`fn` **`224 -> 220`（`-4`）**、**总 `.cap = 0` `3,562 -> 3,541`（`-21`）**、**`inline .cap = 0` `800 -> 789`（`-11`）**；热点 `execution/zxc_module_3e934658e498918b.zig` **`zx_weaken_` 调用 `33 -> 19`（`-14` / `-42.4%`）**，`d0af367a` inline `.cap = 0` `5 -> 1`，`66fe2100` 归零。
    - **`main + execution` 合计**：`zx_weaken_` 调用 **`-23`**、`fn` **`-8`**、**总 `.cap = 0` `-65`**、**`inline .cap = 0` `-28`**。
- **性能与内存**：
    - `smoke_stage1.py`：`w226-stage1` `7.50s / 240 MB / 10.78 MB`、**`w226-stage2` `6.33s / 250 MB / 10.78 MB`**，`verify_tier1` `[2/12]` `6.79s / 251 MB / 10.78 MB`（`STAGE1_SMOKE=PASS`）。
    - `/usr/bin/time -l` 冷运行：`main.json` **`6.11s / 243.1 MiB`**（`peak footprint 237.0 MiB`，`infer 1,844 ms`）；`execution.json` **`7.42s / 333.9 MiB`**（`peak footprint 329.5 MiB`，`infer 2,471 ms`）。
    - `calc.zx`（`--mode app --optimize small`）：`B1` 冷（`--no-cache` + 空 `ZIG_GLOBAL_CACHE_DIR`）**`1.37s / 311.2 MiB`**（`166,248 B`，输出 `'42'`）、暖填充 **`0.64s / 163.3 MiB`**、热复用 **`0.00s / 10.0 MiB`**（`peak 3.6 MiB`）。
- **回归矩阵与门禁**：
    - **`test-ownership-contracts`**：实测运行全部 **`95/95` 通过**（`All 95 tests passed.`，含本次新增 `3` 项全真编译与运行期测试）。
    - `test-loan-lifetime-prototype`：**`97/97` 步骤、`10/10` Zig 用例 + `6/6` Node 模型全绿**；`verify_tier1.py` `[1/12]`–`[8/12]` 全绿（`test-verification` `8/8` + `31 scenarios`）、Batch A `826/830`（仅基线既有 `test-rx-task-output` 32/36）；Batch B（`test-reduce-floating` 362+381、`test-filter-traces`、`test-map-traces`）与 CLI `store_paths_test.ts` (`16/16`) & `watch_test.ts` (`1/1`) 全绿；`REPO_RULES=PASS`、`AUDIT=PASS`。
