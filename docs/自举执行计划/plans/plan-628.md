# Plan 628 — `TK-1` 与 `MVS-5`：嵌套容器 24B 容量保真、移交更新确定性 `zx.drop` 与 `.call`/`.callValue` 双入口去重

> **前置基准**：`HEAD = 1d4345058` · Pinned `stage0` = `w627-stage3` (`17,534,672 B`, SHA-256 `6990d55a6da985fa9edf641c956d2d483ad0886f2010f474273f447b20112311`)
> **基线实测**：`smoke_stage1.py` 3× 空载 `emit 7496ms / wall 10.67s / max_rss 267.3MB`；`zray_fast` `697 KB`；`forest_lru_64x64` `14.460ms / 52.00 MiB`（vs Blood `11.944ms / 17.72 MiB`）；`alloc_churn_mixed` `9.659ms / 2.92 MiB`；`str_push` `0.424–0.529ms / 2.08 MiB`；`main` 生成 `.zig` 中 `both(call+callValue)=133`、`val_Slice(val_)=3`。
> **目标**：零新增表面语法、零生产 `.zig` 修改（`PROD_ZIG: +0 -0`），完成并收口 `[x] TK-1` 与 `[x] MVS-5`（基准重写与 `AstState` 瘦身留待 `MVS-6`）。

## 并发轨道（严格互斥 `--owns` 内置 `Gemini Hydrogen (High)` 子代理轨道）

- [ ] **轨道 A (`--owns packages/genz/src/analysis/state/element_storage.zx packages/genz/src/analysis/state/select.rx packages/genz/src/analysis/invocation/regular/route.zx`) — 嵌套聚合列表 24B 容量保真与 `.call`/`.callValue` 双体消除**：
    - [ ] `state/select.rx`：向 `element_storage` 透传 `boundaries: $in.boundaries` 与 `has_list: $ctx.has_list`。
    - [ ] `state/element_storage.zx`：通过 `publicRoots` 排除跨公开 `Input`/`Output` 边界类型与 `store`/`closure` 状态类型，扫描 `ListUpdate` 与会修改接收者的 `ListOperation`，将内部发生更新/变更的 `List<Object|Tuple>`（含嵌套列表/切片字段且 `child < state.index`、非 `visible`）纳入 `state_elements` 与 `values`，使其统一采用 24B `zx.Slice(val_*)`（保留嵌套切片 `.cap`、消除写前 `.view()` 剥离与读时 `fromSlice(..., 0)` 重包）。
    - [ ] `invocation/regular/route.zx`：在 `!active && allows_allocation && value_function` 时，对输入非嵌套列表聚合的只读 `state_callee`（标量返回、如 `runForestLru` / `nestedMapVecMut`）同样走 `Route.Pointer` 直调 `callValue`，避免为同一函数重复生成 `.call` + `.callValue` 两份完整函数体。

- [ ] **轨道 B (`--owns packages/genz/src/analysis/collections/update/read_row.zx packages/genz/src/analysis/collections/update/prepare_input.zx packages/genz/src/analysis/uniqueness/owned`) — 移交更新路径 `zx.drop` 与作用域别名闭环**：
    - [ ] `collections/update/read_row.zx` 与 `prepare_input.zx`：将 `drop_safe` / `drop_old` 从仅覆盖静态 `flags.in_place` 扩展到 `buffer.transfer`（含 `loop_reuse_plane`），配合 `write.zx` 既有的运行时 `target.cap != 0` 守卫，使 LRU 驱逐（如 `s.nodes[ev_slot] = { ..., payload: [] }`）安全原地回收旧负载。
    - [ ] `uniqueness/owned/drop_value.zx` 与 `drop_value_step.zx`：构造并传递 `TreeLinks`，在经 `ScopeBindingRhs` 穿透局部 `const` 绑定前，校验该符号的其余活跃非纯标量叶子使用之间必须全部两两 `MutuallyExclusive`（超过 16 个则保守 `fail-closed`），封堵多槽共享局部变量被误判 `drop_safe` 导致的双重释放隐患。

- [ ] **轨道 C (`--owns packages/test/tests/ownership/bt17_memory_model_test.zig`) — `TK-1` / `MVS-5` 回归与反例单测**：
    - [x] 新增 4 项端到端回归单测（沿用 `runEmittedModulesTest` + `CountingAllocator` + `FailingAllocator`）：（1）嵌套切片结构体列表经过 `.push` 扩容（`cap > len`）与轮替覆写后保持 `zx.Slice(val_*)` 并按精确 `cap` 回收零泄漏 + 全 OOM 安全；（2）`transfer` 路径 LRU 式 `ListUpdate`（同槽字段改写不发射 `zx.drop`、驱逐写空发射 `zx.drop` 且 300 次 2 KiB 负载淘汰峰值受控 `< 64 KiB`）；（3）反例：局部 `const shared = [...]` 同轮写入两个槽位时不发射 `zx.drop` 且零双释放；（4）带聚合切片参数、标量返回的多模块辅助函数不重复发射冗余 `call` + `callValue` 双函数体。
    - [x] 修复测试 4 `helper_src` 缺少 `export type Input = Data` 与 `export type Output = u64` 导致的分析诊断报错。

- [x] **投影路径胶水修补（主控 — 3 文件小修：`access/projection/{model,walk}.zx` + `expressions/evaluate/read_request.zx`）**：
    - [x] `access/projection/walk.zx` 透传 `state_elements`，对已为 `val_*` 状态布局的 `state_elements` `List<Object|Tuple>` 不再触发 `inline_rows` 专用的 `state.fallback`（避免对已持 `zx.Slice(val_*)` 的元素字段重复套用 `.fromSlice(..., 0)` / `Operation.Rows` 转换）。

- [x] **Rev 2 精确 `dropSafe` 修补（`--owns packages/genz/src/analysis/uniqueness/owned`）**：
    - [x] `drop_scope_safe.zx` + `drop_same_slot.zx`：升级 `isPureScalarRead` 为 `isScalarReadChain`（沿 `Index`/`Field`/`TupleField`/`Unary`/`Length` 最多 4 层且终点为标量）+ `isSameSlotUpdateRead` + `targetSymUsesSafe`（保留 `scopeSymHeapSafe` 兼容）；`sameRefOrNode` 展开 `Scope` 并跨节点匹配 `Field` 链。
    - [x] `drop_safe.zx` + `drop_value.zx`：在 `drop_safe.zx` 统一构建一次 `links` 并透传给 `traceFreshTarget` 与 `dropValueCheck`，移除 `drop_value.zx` 重复 `BuildLinks`。
    - [x] `drop_target.zx` + `drop_target_step.zx` + `drop_target_origin.zx` + `drop_target_lookup.zx`：透传 `types` 与 `links`；`drop_target.zx` 改为分支工作表 + `seen` + `steps < 256`、`ListUpdate` 经 `checkSameSlot` 放行、支持 `Conditional`/`Scope` 分支展开；`drop_target_origin.zx` 与 `drop_target_step.zx` 切换为 `exprs: u32[]` / `next: u32[]`、接入 `targetSymUsesSafe`，`resolveFieldRhs` 支持 `Object`/`Iteration`/`Scope`/`Conditional`/`Reference`。
    - [x] `drop_iter.zx`（`matchesTarget`）与 `drop_iter_derived.zx`（`collectNonDerived`、`resolveFieldValues`）：补充 `seen: bool[]` 去重防止分支指数爆炸。

- [x] **Rev 3 修复 `zc4-dx25` 与 `cz1` 回归（双并发轨道）**：
    - [x] **轨道 S (`--owns packages/genz/src/analysis/state`)**：`element_storage.zx` 拆分出 `mutable_elements`（仅含 `mutable_child`），`select.rx` 对 `roots` 传入 `mutable_elements`；`fresh.zx`（及 `fresh_ref.zx`、`fresh_links.zx`）支持安全局部单定义 `Scope` 引用（禁跨 `Iteration` 且多处引用需两两互斥，`seen` + `steps < 256` 防环，与 `uniqueness/owned` 解耦避免引入 `lowering_host`）；`conversion/emit/rows/` 改为直接 `allocator.alloc`（新增 `rows/allocate.zx`，更新 `rows/index.zx`、`rows/enter.rx`、`build_emit.zx`，删除废弃 `rows/reserve*`）。
    - [x] **轨道 G (`--owns .../program_needs_growth.zx .../growth.rx .../runtime_needs.zx`)**：`program_needs_growth.zx` 去除 `Kind.List => stateStored(...)` 对 `mutate` 的强制置位并移除冗余字段/参数；`runtime_needs.zx` 通过 `has_state_stored` 保留 `zx.Arena` 判定，同步移除 `growth.rx` 冗余 pick。

## 串行收口验收（主控执行）

- [x] 完成并发修改后立即 `kill` 清理全部子代理；串行编译 `w628-stage1` 并重编 `./zig-out/bin/zxc`。
- [x] 跑通 `test-bt17`（常规 + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` `9/9`）、`test-mut`、`test-zc-zero-copy`、`test-ownership-contracts`、`test-cz1`、`test-function-updates`、`test-m2a`、`test-rt-debug`、`test-state`、`test-module-generation`、`test-library-link`。
- [x] 代码生成实测校验（`alloc_churn_mixed.zx`、`forest_lru.zx`、`main.rx`）与空闲隔离 `run_bench.py --only alloc_churn_mixed,str_push,nested_map_vec_mut,forest_lru_64x64` A/B 对比（`forest_lru_64x64` RSS 从 `52.00 MiB` 降至 `23.33 MiB`，校验和 100% 一致）。
- [x] `w628-stage2 == w628-stage3` 三阶段逐字节不动点、`3×` 空载 `smoke_stage1.py`（`10.62–10.64s` / `266–267 MB`）、`compiler -p4/-p0`、`pkgs`、`cli`、根 `zig build -Dstage0=...`。
- [x] `format:check`、`test:rules`、作用域 `zxc lint`、`check_repo_rules.py`、更新 `.cleanup-keep` 并清理缓存、更新 `todos_self_hosted.md` / `wave-628.md` / `HANDOFF.md`、通过 `audit_wave.py --diagnosis-gate` 后全量提交推送。
