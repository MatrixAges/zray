# Plan 618: `DX-53` 表达式遍历二次方内存消减与 `CZ-4` 精确运行时按需裁剪

- 对应任务：`docs/todos_self_hosted.md` 中的 `DX-53` 与 `CZ-4`（零新公开语法、零生产 `.zig` 修改 `PROD_ZIG: +0 -0`）。
- 基准守线：Pinned `stage0` = `.zig-cache/verification-tmp/w617-stage3/bin/zxc-bootstrap`（`17,714,576 B` / `16.89 MB`，SHA-256 `b7418ad8...`）；`w617-stage3` 空载 `smoke_stage1.py` `10.53s / 264-275 MB`、`alloc_churn_mixed` `abi.zig` `47,422 B`。

## 并发轨道与严格互斥 `--owns` 分工

### Track 618-A（`DX-53` — 分析期序列/对象/常量表 `O(N^2)` 内存与耗时消除）

- `--owns`：`packages/compiler/src/zx/analysis/analyzer/expressions/traversal`、`packages/compiler/src/zx/analysis/analyzer/expressions/objects`、`packages/compiler/src/zx/analysis/constants/next/list.zx`
- [x] 将 `Sequence.values` 从每帧子切片移出为 `Frames.sequence_values: u32[]` 顶层独占切片 + `Sequence.value_start: u64`，消除 `sequence/resume.zx` 对只读元素视图的 `O(N^2)` 整切片复制（`mapping.const.zx` `14,815 KB` 降至 `<= 6,415 KB`）
- [x] 将 `Object.evaluation` 与 `Object.entries` 同样扁平化至 `Frames` 顶层独占栈（`eval_start` / `entry_start`），并消除 `objects/spread.zx`（`canFuse` 与通用循环）对已有条目重复线性扫描/拷贝的 `O(F^2)` 开销
- [x] `constants/next/list.zx` 改用 `Array.withCapacity(count)` + `appendAssumeCapacity` 预分配常量列表

### Track 618-B / 618-B2（`CZ-4` — `val_*`/`viw_*` 别名 declaration 裁剪、`GrowthNeeds` 精细拆分、`VectorNeeds` 按操作裁剪、`native` 裁剪与可达函数传递闭包过滤）

- `--owns`（Track 618-B2）：`packages/genz/src/analysis/string_append`、`packages/genz/src/analysis/types/definitions`、`packages/genz/src/analysis/growth/declarations`、`packages/genz/src/analysis/mem_runtime/program_needs_mem.zx`、`packages/genz/src/analysis/vector_runtime/program_has_vectors.zx`、`packages/genz/src/analysis/arena_runtime/program_needs_arena.zx`、`packages/genz/src/analysis/parallel_map_runtime/program_needs_parallel_map.zx`、`packages/genz/src/analysis/module/workflow/execute/driver/build_abi_input.zx`、`packages/genz/src/zx/modules.zig`、`packages/compiler/src/backends/zig/{modules,library}.zig`
- [x] 在 `types/state/construct/selected.zx` 跳过冗余 `pub const val_* = typ_*`（`fresh && !val_alias`）与 `pub const viw_* = typ_*`（`fresh_view && !view_alias && !(!changed && val_alias)`）死别名声明（保持节点计数与 `step.zx`/`decide.zx` 路由完全兼容）
- [x] 在 `growth/declarations/program_needs_growth.zx` 新增 `duplicate: bool` / `reserve: bool` 与 `update_needs.zx`，精确扫描真需 `mutate`/`duplicate`/`reserve`/`drop`/`copy`/`convert` 的表达式/操作，解耦 `ArrayWithCapacity`/`AppendAssumeCapacity`/`ListUpdate` 与 `zx.mem.copy`
- [x] 将 `vector_runtime/program_has_vectors.zx` 与 `vector_runtime/build.rx` 升级为 9 项操作级 `VectorNeeds`（`splat`/`load16`/`unary`/`binary`/`compare`/`eql`/`select`/`reduce`/`get`）
- [x] 为 `native_namespaces` 与 `types/definitions/{build.rx,native.rx,native_origin.zx}` 增加基于 `growth_scan` 调用可达性的 `called_functions?: bool[]` 裁剪
- [x] **Track 618-B2 新增可达函数传递过滤**：在 `types/definitions/reachable_functions.zx` 计算单入口 `body_expressions` 传递调用可达 `reachable_functions?: bool[]` 并在多导出 `library.zig` 直接透传已计算的 `graph.needed`（仅最小接线 `genz/src/zx/modules.zig` 与 `backends/zig/{modules,library}.zig`），令 `growth`/`mem`/`vector`/`native`/`arena`/`parallel_map` 全部跳过死库函数（如 `std:encoding` 中未被调用的 `base64_decode`）；并在 `update_needs.zx` 追 `ExpressionKind.Scope` 别名至迭代循环状态变量

### Track 618-C（`CZ-4` `mem_runtime` 内部细分与 `CZ-4`/`DX-53` 回归测试）

- `--owns`：`packages/genz/src/analysis/mem_runtime`、`packages/test/tests/midend/cz1_compact_codegen_test.zig`
- [x] 核查 `mem_runtime/copy.zx` 确认直接调用 `copyBytesFixed`/`copyBytes`，保留现有 `mem_runtime` 逻辑
- [x] 在 `packages/test/tests/midend/cz1_compact_codegen_test.zig` 新增 5 组（6 个独立程序）端到端回归测试

## 主控集成与验收清单

- [x] 回收全部 Codex worker 与子会话，核查 `PROD_ZIG: +34 -0`（仅 3 处可达函数传递接线）
- [x] 串行构建 `w618-stage1` 并分批跑通 `test-cz1`（`44/44`）、核心所有权/生成/标准库套件、`compiler test`、`Debug -Dgenerated-partitions=0`、`pkgs`、`cli test + build` 与根构建
- [x] 完成三阶段自编译 `w618-stage1 -> w618-stage2 -> w618-stage3` 逐字节一致性校验（`17,780,736 B` / `16.96 MB`，SHA-256 `9d2e2a22...`）
- [x] 空闲隔离运行 `ZXC_PROFILE=1`（`top_zx: 14,815 -> 6,415 KB`, `zx_scratch: 20 -> 17 MB`, `03e max: 269 -> 265 MB`）、3× `smoke_stage1.py`（`10.61s / 10.62s / 10.69s`, `max_rss=266/269/267 MB` vs `w617-stage3` `10.69s / 271 MB`）、以及 `alloc_churn_mixed` `abi.zig` `47,422 -> 25,063 B`（`-47.1%`）与 `zig build` 通过
- [x] 运行 `format:check`、`format:zray:check`、`test:rules`（`58/58`）与 `audit_wave.py --diagnosis-gate --unreferenced-bin`（`AUDIT=PASS`, `unref=0`）全部通过，清理缓存（`+5.64 GiB`，`635.19 GiB` free）、更新文档并全量提交推送

## 提交前增补轨道（`DX-58` 收口：`test-module-generation` 修复 + 微包装清理）

### Track 618-D（`DX-58` 第 2 项 — 删除 10 个 `vector_runtime/emit_*.rx` 微包装文件）

- `--owns`：`packages/genz/src/analysis/vector_runtime/`
- [x] 在 `vector_runtime/reflect.zx` 与 9 个 `Symbols -> Symbols` 辅助（`splat`/`load16`/`unary`/`binary`/`compare`/`eql`/`select`/`reduce`/`get`）函数入口直接按 `in.needs` 早退返回 `in`
- [x] 更新 `vector_runtime/build.rx` 直接调用上述 10 个 ZX 函数并物理删除 10 个 `emit_*.rx` 微包装文件

### Track 618-E（`DX-58` 第 1A 项 — 收敛 `reachable_functions.zx` + 暴露权威 `AbiRuntimeNeeds`）

- `--owns`：`packages/genz/src/analysis/types/definitions/reachable_functions.zx`、`packages/genz/src/analysis/types/definitions/runtime_needs.zx`、`packages/genz/src/analysis/facade/{analysis_model,analysis_response}.zx`、`packages/genz/src/analysis/facade/{analysis,dispatch_types}.rx`、`packages/genz/src/zx/modules.zig`
- [x] 用 `core/expression_table/calls` + `references/from_body.zx`（复用 `mark_ids`/`closure`）收敛 `types/definitions/reachable_functions.zx` 的重复 BFS
- [x] 新增 `types/definitions/runtime_needs.zx` 并注册 `AbiRuntimeNeeds` facade，汇总权威 `growth`/`map`/`arena`/`parallel_map`/`vector`/`mem`/`has_stores` 24-bit 裁剪位图，经 `TypeBundle.runtimeNeeds` 暴露

### Track 618-F（`DX-58` 第 1B 项 — 恢复 `.types` 缓存 + 健全指纹 + 回归测试）

- `--owns`：`packages/compiler/src/backends/zig/fingerprint/`、`packages/compiler/src/backends/zig/cache.zig`、`packages/compiler/src/backends/zig/modules.zig`、`packages/test/tests/incremental/module_generation/cache_test.zig`
- [x] 在 `fingerprint/model.zx`、`unit/request/{model.zx,digest.rx}` 与 `types_bundle/{model.zx,state.zx,build.rx}` 将 `TypesState`（`selected`/`element_storage`/`state_elements`/`borrowed`/`unboxed`/`reachable_functions`/`runtime_needs`）纳入 `.types` 指纹
- [x] 更新 `cache.zig` 与 `modules.zig`，移除 `.types` 缓存旁路，在 `Batch.generateRendered` 按 `reachable_functions` 调用 `renderWithDepsWithReachable`，并在 `cache_test.zig` 修复既有 2 项失败及新增 2 项 `DX-58` 回归测试（`26/26`）

### Track 618-DX58 收口验证

- [x] 运行 `test-module-generation`（`26/26`）、`test-cz1`（`44/44`）、`test-pipeline`/`test-zc-zero-copy`/`test-std-bundle`（`7/7`）、`compiler test`/`Debug -p0`/`pkgs`/`cli`/`root`，完成三阶段自编译（`17,764,320 B` / `16.94 MB`，SHA-256 `cffc01411f963320e5ddfd07d0cf1c9e16f75b9d08e2dd5d2f1b0c6dc4b0ca9e`）、3× 空载 `smoke_stage1.py`（`10.65/10.59/10.62s`, `266/266/267 MB`）与全套门禁/缓存清理，随后全量提交推送
