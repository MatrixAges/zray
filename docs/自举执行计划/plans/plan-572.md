# Plan 572: `DX-30` Phase 2 + `DX-32` 零拷贝 `.cap = 0` 共享降级与热路径去别名 + `AR-29`/`AR-7`/`AR-31`

> 模式：`--diagnosis-gate`（纯语言能力/代码生成/工具链/文档修复里程碑，零 Zig 自举业务迁出混编）  
> 基线：`32cd3d9ba`，pinned `stage0`：`.zig-cache/verification-tmp/w571-stage3/bin/zxc-bootstrap`（已打包 `std:bytes/scan`、枚举穷举 `match`、5 参数私有纯函数）  
> 计划动态调整说明（基于 `w572-stage2/3` 实测反馈与 `2026-12-22 21:08` 行为健康诊断）：
>
> 1. 实测撤除 23 处热路径 `copy(...)` 但保留 `Driver.LoopState`/`HostReply.Loop` 重复别名字段时，`outputs.zx` 将 `emit.lower.*` 标为 `Knowledge.None` 引发每步全表 COW 拷拷贝（`max_rss` `424 MB -> 611 MB`、`execution emit` `9.8s -> 13.93s`）。正确零拷贝根治方案是在数据流源头消除重复别名字段（`read_sync`/`stmt_sync`、`finalize_reply`/`reply.cache`、`owned_iter_cache`/`buffered.rx`、`sort_transform_input`/`worker_used`、`publish_prelude`/`references`、`apply_scope_setup` 无存储分支），仅对确需跨写入存活的冷快照（如每函数一次 `save_symbols`）保留局部显式拷贝，使 `emit.lower.*` 保持静态 `Knowledge.All` 原地更新。
> 2. 既有 `returns_test.zig:4720` 强制要求平铺兄弟返回别名 `{ a: x, b: x }` + `r.a.reverse()[0]` 必须硬拒绝；须严格区分“平铺兄弟别名（硬拒绝）”与“纯容器嵌套快照别名 `{ a: xs, b: [xs] }`（在返回点与循环边界均发射内联 `.cap = 0` 物理 COW 保护，仅放行无本地别名且不需独占容量的 COW 写操作，严禁放宽既有测试）”。
> 3. 修复实测暴露的 3 项具体缺陷：`assignment_value.rx`/`clip_loop.zx` 漏传 `borrowed`、`loop_slots.zx` 扫描整函数 `O(loops × exprs)` 且未追踪 `Reference` 局部绑定导致 `mixed`/`duplicate` 失败、循环体内 `ListUpdate` 因初始值外借导致 `fallback`/`flat-library`/`branch-library` 丢失 `if (cap != 0)` 复用，以及 `slot_origin.zx` 全局记忆化、`trace_return.zx:82` 超预算 fail-closed、`line_map.zx` 超 4 GiB 回退与 `dx46` 排版。

## 共享辅助与唯一归属清单（`AR-31`）

| 共享模块 / 辅助                                                                                                                                        | 唯一归属轨道     | 消费方与约束                                                                                                                                                                      |
| :----------------------------------------------------------------------------------------------------------------------------------------------------- | :--------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/lint/src/policy/const.zx`                                                                                                                    | **Track 572A**   | 定义全部 15 项策略发现码常量（`0..14`），`packages/lint/src/policy/*` 与 `packages/cli/src/cli/lint/policy/const.zx` 共用                                                         |
| `packages/genz/src/analysis/loop_copy/line_offsets.zx`（及 `facade/exports.zx` `loop_copy_line_offsets`）                                              | **Track 572A**   | 基于 `std:bytes/scan` `buildLineOffsets` 的唯一行首偏移构建入口，由 `loop_copy/line_map.zx` 与 `genz/src/zx/render.zig` 共用（`cachedLines` 零双倍拷贝，超 4 GiB 显式处理）       |
| `packages/genz/src/analysis/state/ownership/` 循环与返回边界 `.cap = 0` 内联共享降级原语（`clear_slots` / `clip_loop` / `clip_state` / `clip_return`） | **Track 572B-2** | 供循环边界（`storage_value`/`assignment_value`/`discard_step`）与返回别名边界（`lower_result.zx`）统一复用，零 `zx_weaken_*` 辅助函数，非别名返回与只读循环字段零 `.cap = 0` 污染 |
| `packages/genz/src/analysis/loop_copy/result_aliases.zx` + `return_aliases.zx` 区分平铺兄弟别名与容器快照别名                                          | **Track 572B-2** | 保持 `returns_test.zig:4720` 平铺兄弟别名硬拒绝，同时为纯容器快照别名 `{ a: xs, b: [xs] }` 提供带物理 `.cap = 0` 保障的免手动 `copy(...)` COW 路径                                |

## 严格互斥并发轨道与待办清单

### Track 572A：`DX-30` Phase 2 + `lint/policy` 常量单一事实源（已完成实现）

- **OWNS**: `packages/std/src/bytes_scan`, `packages/genz/src/analysis/loop_copy/line_offsets.zx`, `packages/genz/src/analysis/loop_copy/index.zx`, `packages/genz/src/analysis/facade/exports.zx`, `packages/genz/src/zx/render.zig`, `packages/lint/src/policy`, `packages/cli/src/cli/lint/policy`, `packages/cli/build/source.zig`
- [x] 核查 `packages/std/src/bytes_scan/build_line_offsets.zx` 对 `> 4 GiB` 溢出契约（`integer.narrow` 显式抛 `IntegerOverflow`）并保持 SIMD 64B/16B 零退化
- [x] `packages/genz/src/analysis/loop_copy/line_map.zx` 切换为经 `./line_offsets` 复用 `std:bytes/scan` `buildLineOffsets`（Track 572B-2 顺带补齐超 4 GiB `u64` 精确行号回退）
- [x] 新增 `loop_copy/line_offsets.zx` 并经 `facade/exports.zx` 暴露给 `packages/genz/src/zx/render.zig`，删除 `render.zig` 重复 Zig `indexOfScalarPos` 循环与 `cachedLines` 双倍拷贝，超 4 GiB 返回错误而非吞空
- [x] 在 `packages/lint/src/policy/const.zx` 建立策略发现码 `0..14` 单一事实源并接入 `packages/lint/src/policy/*.zx` 与 `packages/cli/src/cli/lint/policy/const.zx`

### Track 572B-1：消除 `genz`/`compiler` 热路径重复自别名（零热路径拷贝、恢复 `emit.lower.*` `Knowledge.All`）

- **OWNS**: `packages/genz/src/analysis/functions/body/execute`, `packages/genz/src/analysis/fmv`, `packages/genz/src/analysis/expressions/driver`, `packages/genz/src/analysis/expressions/evaluate/buffered.rx`, `packages/genz/src/analysis/expressions/evaluate/buffered_model.zx`, `packages/genz/src/analysis/tasks/parallel/execute/transform`, `packages/genz/src/analysis/tasks/parallel/execute/loop/model.zx`, `packages/genz/src/analysis/tasks/parallel/execute/loop/resume.zx`, `packages/genz/src/analysis/tasks/parallel/execute/loop/run.rx`, `packages/genz/src/analysis/iteration/workflow/execute/advance.rx`, `packages/genz/src/analysis/iteration/workflow/execute/advance_exit.rx`, `packages/genz/src/analysis/iteration/workflow/execute/flow_model.zx`, `packages/genz/src/analysis/transform/execute`, `packages/compiler/src/rx/analysis/program/statements/traversal`, `packages/compiler/src/rx/analysis/program/control/write`
- [x] 将 `Phase.Reply.stmt_sync?: StatementsSync` 改为 `has_stmt_sync: bool`，在消费端（`statements/run.rx` 与 `fmv`）直接按 `$in.source.emit.lower` 构造 `read_sync`，彻底消除 `read_sync` 6 路热路径拷贝与 `emit.lower.{names,used,symbols}` 别名
- [x] 移除 `finalizeLoopReply` / `LoopReply.cache` 重复字段，改在 `iteration/workflow/execute/{advance,advance_exit}.rx` 直接读取 `$in.source.emit.lower.cache`，彻底恢复 `lower.cache` `Knowledge.All` 原地更新
- [x] 移除 `owned_iter_cache.zx` / `buffered.rx` 重复 `cache` 入参（改读 `$in.splice.iteration`，消除双倍 `cloneMap`）
- [x] 移除 `sort_transform_input.zx` / `TransformInput.sort.worker_used` 重复字段（`transform/execute/run.rx` 改读 `$in.source.used`）
- [x] 消除 `publish_prelude.zx` / `Phase.Reply.references` 对 `emit.lower.reference_storage` 的重复返回（零拷贝移出 `lower.reference_storage: []` 至 `reply.references`）
- [x] 修复 `apply_scope_setup.zx` `storage.is_null` 分支不再无谓别名 `lower.symbols`；消除 `control.writer.parallel_symbols` 冗余别名；仅对真正跨写入存活的冷快照（`save_symbols.zx`、`handle_start_borrow.zx`）保留精准显式 `copy(...)`，确保 `main` 与 `execution` 严格检查零告警且 `emit.lower` 保持原地更新

### Track 572B-2：`DX-32` 完整循环内外 `.cap = 0` COW + 修复 `test-function-updates` 352/352 + `returns_test` 156/156 + `dx46` 14/14 + 全局记忆化与 fail-closed

- **OWNS**: `packages/genz/src/analysis/state/ownership`, `packages/genz/src/analysis/iteration/workflow/execute/assignment_value.rx`, `packages/genz/src/analysis/iteration/workflow/execute/storage_value.zx`, `packages/genz/src/analysis/iteration/workflow/execute/discard_step.zx`, `packages/genz/src/analysis/iteration/workflow/execute/storage.rx`, `packages/genz/src/analysis/iteration/workflow/execute/assignment.rx`, `packages/genz/src/analysis/iteration/workflow/execute/body.rx`, `packages/genz/src/analysis/iteration/workflow/execute/emission_model.zx`, `packages/genz/src/analysis/iteration/workflow/execute/emit_assembly.rx`, `packages/genz/src/analysis/iteration/workflow/execute/emit_update.rx`, `packages/genz/src/analysis/iteration/workflow/execute/update_model.zx`, `packages/genz/src/analysis/iteration/workflow/execute/model.zx`, `packages/genz/src/analysis/iteration/workflow/execute/continuation/restore_emit.zx`, `packages/genz/src/analysis/tasks/parallel/execute/loop/input.zx`, `packages/genz/src/analysis/statements/emit/lower_result.zx`, `packages/genz/src/analysis/statements/emit/result.rx`, `packages/genz/src/analysis/statements/emit/model.zx`, `packages/genz/src/analysis/collections/update/buffer.zx`, `packages/genz/src/analysis/uniqueness/function/transfer`, `packages/genz/src/analysis/uniqueness/function/summary`, `packages/genz/src/analysis/uniqueness/function/levels`, `packages/genz/src/analysis/uniqueness/function/plan`, `packages/genz/src/analysis/uniqueness/sites`, `packages/genz/src/analysis/loop_copy`, `packages/test/tests/ownership/returns_test.zig`, `packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig`
- [x] 修复 `clip_loop.zx` + `assignment_value.rx` 漏传 `borrowed` 及 `clear_slots.zx` 跳过 `*const` `borrowed_types`（`emit.cache.borrowed`）
- [x] 修复 `loop_slots.zx` 消除 `O(loops × exprs)` 全函数扫描并接入多平面 `transfers`（`loop_write_plane`/`shared_entry_plane`/`loop_reuse_plane`/`body_local_plane`/`return_alias_plane`），所有位写入就地执行零 `words.with(...)` 整表复制
- [x] 恢复循环内局部线性 `ListUpdate`（`buffered` 与 `in_place`）在循环入口已清 `.cap = 0` 且循环体内无同轮别名时的 `if (cap != 0)` 原地复用，并接入嵌套循环外层入口继承（`test-function-updates` 恢复 **352/352 全绿**）
- [x] 新增 `snapshot_alias_bit = 16` 严格区分 `Alias.Direct`（平铺兄弟返回别名，保持硬拒绝、`returns_test.zig:4720` 零修改 **156/156 全绿**）与 `Alias.Snapshot`（纯容器快照返回别名 `{ a: xs, b: [xs] }`，在返回边界 `lower_result.zx` 以 `O(1)` `return_alias_plane` 与循环边界统一发射内联 `.cap = 0`，零 `zx_weaken_*`）
- [x] 为 `slot_origin.zx` 补齐 64 步零分配快路径、容器叶子早退与 FIFO BFS + `intersectPaths` 全局 DAG 记忆化，修复 `trace_return.zx` 超步数严格 fail-closed（`Alias.Direct`），修复 `line_map.zx` 超 4 GiB 精确 `u64` 回退，修复 `dx46_capacity_exhaustiveness_test.zig` `.spacing` 并新增 20 层菱形 DAG 用例（**14/14 全绿**）

### Track 572C：`AR-29` 9 处文档滞后 + `AR-7` 1 页所有权精简 + `DX-5` 文档检查扩展 + `AR-31` 规范沉淀（已完成实现）

- **OWNS**: `packages/skills/rx`, `docs/zx_design_doc.md`, `docs/rx_design_doc.md`, `rules/代码规范.md`, `docs/zx_migration_friction_diagnosis.md`, `WAY.md`, `packages/test/tests/ergonomics/doc_examples_drift_test.ts`
- [x] 一次性修正 `AR-29` 已核实的 9 处文档滞后
- [x] 完成 `AR-7` 所有权章节 1 页核心精简与进阶分离
- [x] 扩展 `doc_examples_drift_test.ts` 覆盖用户文档与核心设计文档新增正反例（23 正例 + 2 反例 + 13 依赖示例通过）
- [x] 在 `WAY.md` 固化 `AR-31` 并发分工流程纪律

## 主控串行验收清单

- [x] 严格默认所有权检查（严禁 `ZXC_CHECK_OWNERSHIP=0`）下完成 3 阶段冷自编译 `ReleaseSmall`（`-Dgenerated-partitions=4`），`stage2 == stage3` SHA-256 逐字节一致（`ad6cf4f88d1db2e4924d9fa5e429d89ab97c14e7210b575a94354c1a2e797172`，`14,978,288 B` / `14.28 MB`）
- [x] 空闲隔离 3× `smoke_stage1.py --bin "$S3" --max-bin-mb 0.0 --max-wall-s 12.0 --max-rss-mb 1200.0`：`11.84s / 11.74s / 11.89s`（均值 `11.82s`，峰值 RSS `595–638 MB`，全数 `STAGE1_SMOKE=PASS`；剩余私有辅助函数切片 `.with(...)` 隐式拷贝已建档 `DX-34` 于下波系统根治）
- [x] `packages/pkgs` + `packages/cli` (`ReleaseSafe`)、`compiler test`、`cli test`、`test-function-updates` (`Debug` **352/352**)、`test-ownership-contracts` (**156/156**)、`test-dx46` (**14/14**)、`test-dx123`、`test-private-functions`、`test-generators` (`Debug` + `ReleaseSafe`)、`test-cached-ownership`/`test-value-return`/`test-field-facts`/`test-arena`/`test-verification`、`test-zc-zero-copy` (`Debug`/`ReleaseSafe`/`ReleaseSmall`)、`doc_examples_drift_test.ts`、`test_repo_rules.py` (33/33)、`check_repo_rules.py --report-unreferenced-bin "$S3"` (`REPO_RULES=PASS`)、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin "$S3"` (`AUDIT=PASS`) 全绿
