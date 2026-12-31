# Plan 575: `DX-36` 收回循环入口误清 `.cap = 0`（`-200+ MiB` RSS）与返回别名分析冗余开销（`-400+ ms` emit）

> 模式：`--diagnosis-gate`（纯 `genz` 所有权精度与静态分析性能修复，零新公开语法、零业务绕写、严格保住所有权健全性；完成后经冷态三阶段不动点验证并晋升新 `stage0`）  
> 基线：`72f9db359`，pinned `stage0`：`.zig-cache/verification-tmp/w573-stage3/bin/zxc-bootstrap`（`14.30 MB`，空闲隔离实测 `wall=11.67s max_rss=595MB`，`infer=2815ms emit=7950ms write=396ms`）  
> 实证依据：隔离剖析证实三大根因——（1）`commit_expression_rows.zx:73` 对 `Definition.Input` 切片字段进入循环时误发 `((operand_53).offsets).cap = 0`，在 `lowercase.zx` 两个大常量表函数上制造 ~389 MiB `O(N^2)` 偏移复制；（2）`heap/push_slots.zx` 与 `heap/slot_count.zx` 嵌套 `pop`+内层 `push` 循环触发 6/4 处 `.cap = 0`，在函数属性分析阶段多占 ~60 MiB；（3）`output_aliases.zx` 仅按 `has_calls` 对 233 万返槽盲调 `traceReturn`，且 `result_aliases.zx` 逐槽分配 `Origin[]`，带来 `+439–475ms` 耗时。

## 共享辅助与唯一归属清单（`AR-31`）

| 共享模块 / 辅助                                                                                                                                                                                                           | 唯一归属轨道   | 消费方与约束                                                                                                                                                                                                                                                                                                                                              |
| :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/genz/src/analysis/uniqueness/function/transfer/{loop_writes,carried_slot}.zx` & `packages/genz/src/analysis/state/ownership/loop_slots.zx`                                                                      | **Track 575A** | 修复 `shared_entry_plane` 误判（循环体本地线性 `root.linear && body_local` 时保留调用方传入的运行时 `.cap` 由 `reserveExclusive` 安全决策）与 `carried_slot.zx` 穿透 `ListOperation`/`ListUpdate`，彻底消除 `commit_expression_rows` 与 `heap/{push_slots,slot_count}` 冗余 `.cap = 0`                                                                    |
| `packages/genz/src/analysis/uniqueness/function/summary/output_aliases.zx` & `packages/genz/src/analysis/loop_copy/{result_aliases,slot_origin,function_return_aliases}.zx`                                               | **Track 575B** | 消除 `result_aliases.zx` 对非平凡大结构体的 `s.slot = 0` 双遍重扫、将大函数 `s.positions > 16384` 收敛为路径级 `check_budget`、跳过 `count <= 1` 被调并缓存已查被调、惰性分配 `flags`，保持 100% 语义等价                                                                                                                                                 |
| `packages/genz/src/analysis/uniqueness/function/prepare/{alias,model,return_aliases,retain}.zx`, `prepare/build.rx`, `levels/model.zx`, `summary/output_aliases.zx`, `packages/genz/src/zx/uniqueness/program/bodies.zig` | **Track 575C** | 将不依赖 callee 摘要的 `direct` 返回别名、`direct_calls`、`body_calls` 与 `complex_nodes` 上移至每函数体仅并行执行一次的 `Prepared.Facts` 缓存，彻底消除 300 轮 `settle` 批处理中对递归 SCC（`dispatch.zx` 26×、`next.zx` 27×、`complete.zx` 30×、`calls/enter.zx` 29× 等）重复重算 `resultAliases`、`scanCalls` 与 `definitions.kind.map` 的关键路径开销 |

## 严格互斥并发轨道与待办清单

### Track 575A：`P0` 循环入口误清 `.cap = 0` 根治与嵌套遍历栈容量传承

- **OWNS**: `packages/genz/src/analysis/uniqueness/function/transfer/loop_writes.zx`, `packages/genz/src/analysis/uniqueness/function/transfer/carried_slot.zx`, `packages/genz/src/analysis/state/ownership/loop_slots.zx`, `packages/test/tests/ownership`
- [x] 修复 `loop_writes.zx` `shared_entry_plane` 判定并扩展 `carried_slot.zx` 穿透 `ListOperation`/`ListUpdate`（实测 `commit_expression_rows` 与 `heap/push_slots` 均降至 0 处 `.cap = 0`，`smoke_stage1.py` 峰值 RSS 从 `589–658 MB` 稳定回落至 **`428 MB`**！）
- [x] 在 `packages/test/tests/ownership/returns_test.zig` 补齐正反例回归测试（`test-ownership-contracts`、`test-zc-zero-copy` 与 `test-function-updates` 352/352 全绿）

### Track 575B：`P1` 返回别名分析消除 `result_aliases` 双遍重扫与无效 `traceReturn`

- **OWNS**: `packages/genz/src/analysis/uniqueness/function/summary/output_aliases.zx`, `packages/genz/src/analysis/loop_copy/{result_aliases,slot_origin,function_return_aliases}.zx`
- [x] 在 `output_aliases.zx` 将 `s.positions > 16384` 收敛为路径级 `check_budget`、在 `scanCalls` 跳过 `count <= 1` 并缓存已查被调、惰性分配 `flags`
- [x] 在 `result_aliases.zx` 移除 `s.slot = 0` 重扫循环（改用 `contiguous`/`sparse` 前缀展开），首轮 `smoke_stage1.py` 耗时由 `11.77s` 降至 `11.65s`、`05c1_settle_done` 降 `-107ms`（实证 `Usage.Shared` 全局快路径不等价，已放弃）

### Track 575C：`P1` 将 callee 无关返回别名事实缓存至 `Prepared.Facts`（消除 `settle` 300 轮关键路径重算）

- **OWNS**: `packages/genz/src/analysis/uniqueness/function/prepare`, `packages/genz/src/analysis/uniqueness/function/levels/model.zx`, `packages/genz/src/analysis/uniqueness/function/summary/output_aliases.zx`, `packages/genz/src/zx/uniqueness/program/bodies.zig`
- [x] 拆分叶模块 `prepare/alias.zx` 定义 `Alias`（由 `levels/model.zx` 重导出，严格无环），在 `prepare/model.zx`、`prepare/return_aliases.zx`、`prepare/build.rx`、`prepare/retain.zx` 与 `bodies.zig` 为每个多槽函数体一次性并行预计算并保留 `{ direct, direct_calls, body_calls, complex_nodes }`
- [x] 改写 `output_aliases.zx` 直接消费 `body.facts.return_aliases`：当 `direct_calls` 为空且 `body_calls` 中无被调带别名位时 `O(1)` 零分配返回 `prepared.direct`，仅在存在带别名被调时走 `outputAliased` / `traceReturn` 增量合并，保持 100% 语义等价与严格格并序（`None < Snapshot < Direct`）

## 主控串行验收清单

- [x] 小范围试点：检查生成 Zig 中 `commit_expression_rows` 与 `heap/push_slots` 确认多余 `.cap = 0` 全部归零，`test-function-updates` (352/352 Debug)、`test-ownership-contracts`、`test-zc-zero-copy` 与新增所有权回归测试全绿
- [x] 冷态三阶段不动点（`w575-stage1 -> w575-stage2 -> w575-stage3`，`stage2 == stage3` SHA-256 `25350856946bb3117006117d49c2c24c66f60fb326f80eb792cbf3c15e902a8d` 逐字节一致，`14.27 MB`）并晋升 `w575-stage3`
- [x] 空闲隔离连续 3 次 `smoke_stage1.py --bin w575-stage3` 验证峰值 RSS 回落至 **`426 / 427 / 426 MB`**（降 `-169 ~ -232 MB`）、耗时收敛至 **`11.48s / 11.51s / 11.42s`**（`05c1_settle_done` 从 `1,540ms` 降至 `1,209ms`）
- [x] 全套单测（`compiler test`、`cli` 构建与单测、`test-private-functions` 13/13、`test-dx123`、`test-dx46`、`test-generators` ReleaseSafe+Debug、`test-verification`、`doc_examples_drift_test.ts`、`test_repo_rules.py` 33/33）与 `check_repo_rules.py` / `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin "$S3"` 全绿
