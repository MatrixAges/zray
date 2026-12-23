# Plan 573: `DX-33` 全仓静态分析与求解递归上限统一（零 fail-open）+ `DX-34` 私有辅助函数切片原地降级、`borrowed-param-cow-copy` Lint 与 `render.zig` 单次分配

> 模式：`--diagnosis-gate`（纯语言健全性/零拷贝代码生成/诊断 Lint 里程碑，零 Zig 自举业务迁出混编）  
> 基线：`7af639629`，pinned `stage0`：`.zig-cache/verification-tmp/w572-stage3/bin/zxc-bootstrap`（`14.28 MB`，`stage2 == stage3` 逐字节一致）  
> 架构口径：严格执行 Rust + Swift 结合方案——（1）所有权/别名/写时复制分析无小深度截断、显式栈 + 全局记忆化、预算触顶严格 fail-closed 降级为共享/写时复制；（2）类型/哈希/契约/符号执行等必须给出精确结论的求解器统一 `packages/core/src/const.zx` `max_recursion_depth: u64 = 128`（与语法嵌套上限 `max_nesting_depth: u64 = 256` 明确分工），触顶或非法索引直接报错，绝不静默截断放行；（3）在 `genz/inline` 为更新容器参数的纯私有辅助函数打通循环内与多调用点内联 + SROA 原地切片更新降级（零新语法、不引入 `mut`/`inout`），配套 `hint[borrowed-param-cow-copy]` 诊断、收口 `slot_origin`/`trace_return` 重复小集合升级样板与 `render.zig` 精确溢出错误码及单次分配。

## 共享辅助与唯一归属清单（`AR-31`）

| 共享模块 / 辅助                                                                              | 唯一归属轨道   | 消费方与约束                                                                                                                                 |
| :------------------------------------------------------------------------------------------- | :------------- | :------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/core/src/const.zx` (`max_recursion_depth: u64 = 128`)                              | **Track 573A** | 精确求解/递归上限单一事实源（与 `max_nesting_depth = 256` 分工），供 `compiler` 哈希、验证、类型检查等复用                                   |
| `packages/genz/src/analysis/loop_copy/seen_keys.zx`（或同类小集合升级共享模块）              | **Track 573B** | 消除 `slot_origin.zx` 与 `trace_return.zx` 重复的 `< 32` 线性扫描转 `Set`/`Map` 样板                                                         |
| `packages/genz/src/zx/render.zig` `LineOffsetsError` + 单次分配 `buildLineOffsets`           | **Track 573B** | 精确区分 OOM 与 `SourceTooLarge`（`> 4 GiB`），同步 `library.zig`/`verified_compile.zig`/`cli/loop_copy.zig` 调用方                          |
| `packages/genz/src/analysis/inline/` 容器更新辅助识别与循环内联选择                          | **Track 573C** | 面向所有含切片/容器更新（`.with`/`.push`/`.pop`/`.concat` 等）的纯私有辅助函数，严格受 `inline_budget` 约束，零硬 `noinline`                 |
| `packages/lint/src/policy/const.zx` (`borrowed_param_cow_copy: u8 = 15`) + `borrowed_cow.zx` | **Track 573C** | 策略发现码单一事实源，接入 `advisory.zx` 与 `packages/cli/src/cli/lint/policy/{const,evaluate}.zx`（非阻断 `hint[borrowed-param-cow-copy]`） |

## 严格互斥并发轨道与待办清单

### Track 573A：`DX-33` Core 与 Compiler 递归上限统一及零 fail-open 清理

- **OWNS**: `packages/core/src/const.zx`, `packages/compiler/src/rx/analysis/project/mixed/cutoff`, `packages/compiler/src/rx/analysis/project/mixed/local_ref_init`, `packages/compiler/src/rx/analysis/inference`, `packages/compiler/src/verification/graph`, `packages/compiler/src/verification/execution`, `packages/compiler/src/zx/analysis/analyzer/capability/contains.zx`, `packages/compiler/src/zx/analysis/analyzer/collections/parallel_map/purity.zx`, `packages/compiler/src/zx/ir/canonical/native`, `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`
- [x] 在 `packages/core/src/const.zx` 增设 `export const max_recursion_depth: u64 = 128`（保留 `max_nesting_depth: u64 = 256` 专用于语法/别名嵌套）
- [x] 修复 `packages/compiler/src/rx/analysis/project/mixed/cutoff/hash_type.zx`（及 `mixed/cutoff/` 调用方）：禁止在 `index >= types.kinds.length || depth >= 64` 时静默拼接 `[255, index]` 截断结构哈希，改为去环/128 层上限（`max_recursion_depth`）并在非法或超限时显式返回错误信号阻止静默命中缓存
- [x] 修复 `packages/compiler/src/rx/analysis/project/mixed/local_ref_init/type_check.zx`（`st.depth < 32` -> `max_recursion_depth` 且触顶仍为 `Kind.Optional` 时 fail-closed 拒绝）
- [x] 统一 `verification/graph/const.zx` 引用 `max_recursion_depth`；复核 `verification/execution/expression/const.zx`、`rx/analysis/inference/` 全部 8 处深度循环、`analyzer/capability/contains.zx`、`parallel_map/purity.zx` 与 `zx/ir/canonical/native/{type_walk,type_bounds}.zx`，彻底消除任何静默 fail-open 截断（保留既有测试锁定的 `name.zx` 256、`yield_all_enter.zx` 16 与 `describe_type.zx` 4）
- [x] 在 `packages/test/tests/ergonomics/dx123_diagnostics_test.zig` 新增精确求解超过 128 层递归上限与非法/超深类型哈希报错的回归测试

### Track 573B：`DX-33` `genz` 所有权/别名/堆/边界 fail-closed 清查 + `DX-34` 小集合去重与 `render.zig` 溢出错误/单次分配

- **OWNS**: `packages/genz/src/analysis/uniqueness`, `packages/genz/src/analysis/loop_copy`, `packages/genz/src/analysis/heap`, `packages/genz/src/analysis/bounds`, `packages/genz/src/analysis/iteration/fields/capacity`, `packages/genz/src/zx/render.zig`, `packages/compiler/src/backends/zig/library.zig`, `packages/compiler/src/verified_compile.zig`, `packages/cli/src/cli/loop_copy.zig`, `packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig`
- [x] 将 `packages/genz/src/analysis/uniqueness/function/transfer/empty_walk.zx` 从 32 层递归改为显式栈 + 携带引用归一 + 全局 `(node, slot)` 协归纳记忆化，消除爆栈与菱形指数爆炸并严格 fail-closed（返回 `false`）
- [x] 逐一复核并修复 `loop_copy/{aliases_related,bound_in_loop,classify_readonly,is_empty_list,peel_result,peel_root,resolve_slot_expr,resolve_slot_path}.zx`、`heap/{push_slots,slot}.zx`、`uniqueness/function/{plan/flags,transfer/peel_target}.zx`、`uniqueness/sites/access_path.zx`、`bounds/{invariant,upper_bound}.zx` 与 `iteration/fields/capacity/{outer_slice,resolve_symbol}.zx` 中全部小步数/深度截断，确保零 fail-open（预算触顶保守视作共享/别名/非空/未知）
- [x] 抽离 `loop_copy/slot_origin.zx` 与 `trace_return.zx` 重复的小数组转 `Set`/`Map` 升级样板为 `loop_copy/seen_keys.zx`，核查零无用字段残留
- [x] 修复 `packages/genz/src/zx/render.zig:158-184`：精确透传 `SourceTooLarge` 与 `OutOfMemory`（同步更新 `library.zig`），并经 `line_offsets.zx` `exact` 模式消除 `buildLineOffsets` 临时 `ArenaAllocator` + `allocator.dupe` 双倍拷贝
- [x] 在 `packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig` 补齐超深嵌套、菱形 DAG fail-closed COW 与 `buildLineOffsets` 单次分配回归测试

### Track 573C：`DX-34` `genz/inline` 私有辅助函数切片原地降级 + `borrowed-param-cow-copy` Lint + 回归测试

- **OWNS**: `packages/genz/src/analysis/inline`, `packages/genz/src/const.zx`, `packages/lint/src/policy`, `packages/cli/src/cli/lint/policy`, `packages/test/tests/language/private_functions_test.zig`
- [x] 在 `packages/genz/src/analysis/inline/selection/updates_container.zx` 识别直接以容器（或 Tuple 含容器）入参并执行容器更新后返回该容器类型的纯私有辅助函数
- [x] 改造 `packages/genz/src/analysis/inline/selection/find.zx`（及 `lower_selection.zx`/`apply.zx`）：支持安全遍历 `ExpressionKind.Iteration` 循环体内部调用点，对容器更新辅助函数在受控成本预算（192）内放行多调用点与大调用方内联，并经 `inline/sroa/apply.zx` 直接命中原地写入（`main` 消减 24 个、`execution` 消减 8 个独立辅助函数）
- [x] 在 `packages/lint/src/policy/const.zx` 新增 `borrowed_param_cow_copy: u8 = 15`，于 `packages/lint/src/policy/borrowed_cow.zx` + `advisory.zx` 及 `packages/cli/src/cli/lint/policy/{const,evaluate}.zx` 落地非阻断 `hint[borrowed-param-cow-copy]` 诊断
- [x] 在 `packages/test/tests/language/private_functions_test.zig` 补齐“循环内调用私有辅助函数执行 `.with()`（含多调用、提前返回与内嵌循环）”生成 Zig 零 `.dupe`/`.duplicate`、单次初值分配与 `hint[borrowed-param-cow-copy]` 正反例回归测试（13/13 全绿）

### Track 573D（动态反馈收口）：消除 `uniqueness/function/transfer` 5 平面 3× 拷贝（收回峰值 RSS 与 `smoke_stage1.py` 耗时）并修正 `private_functions_test.zig` 断言范围

- **OWNS**: `packages/genz/src/analysis/uniqueness/function/transfer`, `packages/test/tests/language/private_functions_test.zig`
- [x] 将 `transfer/build.zx` 改为默认 1 平面（`1 * stride`），`precompute_bodies.zx` 不再接收与整表拷贝 `transfers`（仅按需返回 `1 * stride` `body_local`），`guard_iterations.zx` 仅操作 1 平面；`loop_writes.zx` 仅在确实命中循环内 `List` 写操作时按需分配并一次拼装 5 平面（无循环列表写的函数保持 1 平面返回）
- [x] 修正 `packages/test/tests/language/private_functions_test.zig`：`mark_source` 零拷贝断言限定在 `pub fn executeIn` 函数体，`cuts_source` 接入 `ArenaAllocator` + `FailingAllocator(.fail_index = 1)` 同时验证零泄漏与仅一次初值分配；同步修正 `docs/rx_design_doc.md:419` 围栏标识为 `zx`

## 主控串行验收清单

- [x] 严格默认所有权检查下完成 3 阶段冷自编译 `ReleaseSmall`（`-Dgenerated-partitions=4`），`stage2 == stage3` SHA-256 逐字节一致（`0d2dd67137a49b0fb39f84c991f4ac8478bfcd8c63877e9669e5eb7d8e19fd14`，`14,994,880 B` / `14.30 MB`）
- [x] 空闲隔离 3× `smoke_stage1.py --bin "$S3" --max-bin-mb 0.0 --max-wall-s 12.0 --max-rss-mb 1200.0`：`11.77s / 11.75s / 11.78s`（均值 `11.77s`，峰值 RSS `589–658 MB`，全部 `STAGE1_SMOKE=PASS`）
- [x] `packages/pkgs` + `packages/cli` (`ReleaseSafe`)、`compiler test`、`cli test`、`test-dx123`、`test-dx46`、`test-private-functions` (13/13)、`test-function-updates` (`Debug` **352/352**)、`test-ownership-contracts` (**156/156**)、`test-generators`、`test-verification`、`test-zc-zero-copy`、`doc_examples_drift_test.ts` (23 正 + 2 反 + 13 依赖)、`test_repo_rules.py` (33/33)、`check_repo_rules.py --report-unreferenced-bin "$S3"`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin "$S3"` 全绿
