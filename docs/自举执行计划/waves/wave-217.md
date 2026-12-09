# Wave 217 归档：P0 Step A 试点 1 —— 只读不逃逸调用临时借用去弱化（免发射 `zx_weaken`）

- **基线提交**：`master@753474acf`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 1（Step A 最小切片试点 1）** —— 纯只读不逃逸入参调用免发射 `zx_weaken` 并恢复 `*const` 直传，与无关删 Zig 波次严格隔离。

## 1. 改动摘要

1. **声音性前置加固（[writes.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/writes.zx)）**：
    - 将所有会检查 `.cap` 并可能原地复用、重分配或写穿缓冲区的操作保守计入被调方 `written` 摘要：`CollectionKind.Push`、`CollectionKind.Concat`、全部 `CollectionKind.Splice`（删除仅用于区分前缀 splice 的 [prefix.zx](../../../packages/genz/src/analysis/uniqueness/flow/body/prefix.zx)），以及 `TransformKind.{Sort, Map, Filter}`。
2. **纯只读不逃逸调用免弱化（`genz/src/{analysis/uniqueness,zx/uniqueness}`）**：
    - 将 `metadata.return_only` 透传至函数体模型（[levels/model.zx](../../../packages/genz/src/analysis/uniqueness/function/levels/model.zx)、[visits.zig](../../../packages/genz/src/zx/uniqueness/program/visits.zig)）。
    - 修复 [transfer/selected.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/selected.zx) 此前跳过标量/枚举/错误集返回调用 `transfers` 计算的遗漏，使所有 `ExpressionKind.Call` 统一纳入 `transfers` 求解。
    - 将 `operations` 经 [plan/model.zx](../../../packages/genz/src/analysis/uniqueness/function/plan/model.zx)、[plan/visit.rx](../../../packages/genz/src/analysis/uniqueness/function/plan/visit.rx)、[plan/finish.rx](../../../packages/genz/src/analysis/uniqueness/function/plan/finish.rx) 传至 [transfer/build.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/build.zx)：对 `return_only[callee] == true && !held[callee][slot] && !written[callee][slot]` 的入参槽位直接置位 `transfers`，从而在不修改既有 ABI 借用判定流的情况下使 `needed` / `clip_needed` 自动收敛为 `false`、恢复 `*const` 直传并保留调用方 `.cap > 0` 独占权。
3. **正反向所有权与声音性回归测试（[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 新增 3 组端到端生成 Zig + `zig test` 运行期实测用例：只读调用免 `zx_weaken_` / `.cap = 0` 且调用后保持兄弟/原列表 `.cap > 0` 可原地 `push`；部分结构体字段返回时仅弱化返回字段、隔离不弱化只读兄弟字段；被调方执行 `map` / `filter` / 非前缀 `splice` / `push` / `concat` 时绝不写穿调用方存活列表。

## 2. 量化结果与门禁验收（实测对照 `w216-stage2`）

| 指标                                                                  | `w216-stage2` 基线                           | `w217-stage2` 实测                                                                                           | 净变化                                                              |
| :-------------------------------------------------------------------- | :------------------------------------------- | :----------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------ |
| **`zxc-bootstrap` 二进制 / `__TEXT`**                                 | `11,535,664 B` (`11.00 MB`) / `11,326,721 B` | **`11,470,000 B` (`10.94 MB`) / `11,265,385 B`**                                                             | **`-65,664 B` / `-61,336 B`**                                       |
| **生成 `main` `zx_weaken` (def / call / `call_arg` / `.cap=0`)**      | `1,283 / 1,578 / 1,014 / 7,196`              | **`888 / 1,054 / 488 / 5,163`**                                                                              | **`-30.8% / -33.2% / -51.9% / -28.3%`**                             |
| **生成 `execution` `zx_weaken` (def / call / `call_arg` / `.cap=0`)** | `604 / 832 / 550 / 2,740`                    | **`397 / 579 / 297 / 2,265`**                                                                                | **`-34.3% / -30.4% / -46.0% / -17.3%`**                             |
| **生成 Zig 总规模（`main + execution`，不含 `original/`）**           | `90,326,854 B` / `1,913,255 L`               | **`89,615,025 B` / `1,890,900 L`**                                                                           | **`-711,829 B` / `-22,355 L`**                                      |
| **`smoke_stage1.py` (`main.json`, 2x)**                               | `6.17–6.53s / 240 MB / 11.00 MB`             | **`6.20–6.57s / 232 MB / 10.94 MB`**                                                                         | **`-8 MB` RSS / `-0.06 MB` 体积**                                   |
| **`manifests/execution.json` (`ZXC_PROFILE=1 /usr/bin/time -l`)**     | `337.8 MiB / 7.44s`                          | **`338.3 MiB / 7.48s`**                                                                                      | 持平（无尖峰，`06b cur_rss +201MB`）                                |
| **`calc.zx` (`--mode app --optimize small`)**                         | 暖工具链+冷 ZIG_GLOBAL_CACHE —；暖 `0.68s`   | **`B1` `1.38s / 312.14 MiB`；填充 `0.69s / 169.3 MiB`；热重编 `0.00s / 11.8 MiB`（`167,272 B`，输出 `42`）** | 全绿                                                                |
| **按位不动点校验 (`stage2 == stage3`)**                               | `8834b2ad...`                                | **`92706ae22fcdc9f689ff64b3f8f657e9d633df5f0039fccddd1a4f43c71af246`**                                       | **`w217-stage2 == w217-stage3` 精确一致（晋升为 line 1 `stage0`）** |

- **回归矩阵与门禁**：
    - `test-ownership-contracts`、`test-loop-string-copy`、`test-midend-opt`、`test-map-set`、`test-module-generation` 全部通过；
    - `verify_tier1.py` `[1/12]`–`[8/12]`（含 `compiler`、`pkgs`、`cli`、`test-arena`、`test-verification`）全部通过，`[9/12]` Batch A `826/830`（仅存与历史基线一致的 `test-rx-task-output` 32/36，零新增失败），Batch B（`test-reduce-floating`、`test-filter-traces`、`test-map-traces`）与 CLI `store_paths_test.ts` (16/16)、`watch_test.ts` (1/1) 全部通过；
    - `check_repo_rules.py --files --base HEAD --check-serve` -> **`REPO_RULES=PASS`**；`audit_wave.py --base HEAD --diagnosis-gate --check-serve` -> **`AUDIT=PASS`**。
