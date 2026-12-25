# Plan 603: `MVS-3` (`genz` `mut` `*T` 后端直降与 SwissTable 槽位指针) + `MVS-4`（三阶段晋升 `stage0`）

> **关联任务**：[todos_self_hosted.md](../../todos_self_hosted.md) `MVS-3`、`MVS-4` · [zx_mut_mutable_value_semantics_plan.md](../../zx_mut_mutable_value_semantics_plan.md)
> **基线 `stage0`**：`.zig-cache/verification-tmp/w602-stage3/bin/zxc-bootstrap`（`16.51 MB`, SHA-256 `89bcceadac734fbd26a3d2228eaaa70536500eb8eb5f48e6f3bc1c2e2c8ff57f`）
> **晋升产物**：`.zig-cache/verification-tmp/w603-stage3/bin/zxc-bootstrap`（`16.67 MB` / `17,482,688 B`, SHA-256 `aac49841bc734fbd26a3d2228eaaa70536500eb8eb5f48e6f3bc1c2e2c8ff57f`）

## 并发执行轨道（严格互斥 `--owns`）

- [x] **Track 1 (`w603-t1-map-runtime`)**：SwissTable `getPtr` / `getOrPutDefaultSlow` / `getOrPutDefaultEntry` / `getOrPutDefaultPtr`
    - `--owns`: `packages/genz/src/analysis/map_runtime`
    - 在 `packages/genz/src/analysis/map_runtime/declarations/mutate/get_or_put_ptr.zx` 新增 `getPtr`、`getOrPutDefaultSlow`、`getOrPutDefaultEntry`、`getOrPutDefaultPtr`（遵守 100% 结构化 `runtime_ast` + `ast/context`、CoW 保护、`ms == 0` 快速插入守卫），在 `declarations/build.rx` 接入，并在 `opt_to_state.zx` 修复可选切片分支 `@as(?zx.Slice(T), ...)` 类型对齐。
- [x] **Track 2 (`w603-t2-mut-abi-analysis`)**：多参数 `mut_mask` 位 31 消歧与 `genz` `state`/`value`/`uniqueness`/`loop_copy` 独占分析
    - `--owns`: `packages/compiler/src/zx/analysis/analyzer/module/privates`, `packages/compiler/src/zx/modules/source_signature`, `packages/genz/src/analysis/state`, `packages/genz/src/analysis/value/summary.zx`, `packages/genz/src/analysis/uniqueness`, `packages/genz/src/analysis/loop_copy`
    - `resolve_params.zx` 与 `default_mut.zx` 设 `mut` 形参上限 `< 31` 并在 `count > 1 && mut_mask != 0` 时置位 31（`0x80000000`）；`value/summary.zx` 对 `mut_mask != 0` 启用统一 `State` 表达；`state/{grown_table,element_storage,borrowing}` 支持 `MutRef`/`MutProject`/`MutWrite` 与 `state_elements` 列表状态元素存储；`uniqueness/` 与 `loop_copy/` 识别 `mut` 参数与 `MutBind` 为独占可原地更新根。
- [x] **Track 3 (`w603-t3-mut-codegen`)**：`genz` `*T` 函数/调用降级与 `MutBind`/`MutProject`/`MutWrite`/`MutRef` 结构化代码生成
    - `--owns`: `packages/genz/src/zx/lower.zig`, `packages/genz/src/analysis/lower_state`, `packages/genz/src/analysis/access`, `packages/genz/src/analysis/functions`, `packages/genz/src/analysis/invocation`, `packages/genz/src/analysis/value/call`, `packages/genz/src/analysis/module/workflow`, `packages/genz/src/analysis/statements`, `packages/genz/src/analysis/expressions`, `packages/genz/src/analysis/tasks/parallel/execute`, `packages/genz/src/analysis/iteration`, `packages/genz/src/analysis/binding`, `packages/genz/src/analysis/collections`, `packages/genz/src/analysis/inline/plan.zx`
    - 透传 `entry_mut_mask`/`mut_mask`、`mut_pointer_symbols`/`mut_entry_shadows`/`mutated_const_symbols`；阻止对含 `mut` 形参函数的 IR 内联；单/多参 `mut` 签名与跨分区 `signatures.zig` 对齐；Scale A 指针直传与调用/投影/写入后 `cache.current_gen += 1` 失效；`MutProject` 支持 `Map` `getOrPutDefaultEntry`/`getOrPutDefaultPtr` 及切片 `.cap == 0` 保护后单次边界检查 `&arr.ptr[idx]`；`MutWrite` 索引目标绑定临时指针槽位消除 `}.* = ...` 并生成原地直写与 `void` `mut` 调用表达语句。
- [x] **Track 4 (`w603-t4-mut-e2e-tests`)**：`mut` 端到端编译执行与生成 Zig 回归套件
    - `--owns`: `packages/test/tests/ownership/mut_lowering_test.zig`, `packages/test/build.zig`
    - 新建 `mut_lowering_test.zig` 覆盖单/多参、跨模块导出、Scale A 透传、Map `?? []` 与标量槽位、切片/结构体/嵌套投影与 `.rodata` 安全、单参元组与多参消歧及 `CountingAllocator` 分配次数验证（支持识别 `zx_abi.val_*` 切片别名），并接入 `test-mut`。

## 主控串行验收清单（`MVS-3` + `MVS-4`）

- [x] `audit_wave.py --base HEAD --wave-gate --check-serve` 返回 `AUDIT=PASS`
- [x] `w603-stage1`（`bootstrap-stage test`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）构建与编译器单测全绿
- [x] `test-mut`（含 `mut_test.zig` `12/12` 与 `mut_lowering_test.zig` `7/7`）19/19 全绿
- [x] `w603-stage2 == w603-stage3` 三阶段自编译 SHA-256 逐字节一致（`aac49841bc73c94101c2313f7418c5fd5009764bf250490dc0813236ffa1645b`，`16.67 MB`，`MVS-4` 晋升）
- [x] `packages/cli`、`packages/pkgs`、`-Dgenerated-partitions=0`（`Debug`）与三批 `packages/test` 核心套件（12/12 目标，含 `test-state-runtime` `33/33`、`test-std-bundle` `7/7`）全绿
- [x] 2× 严格空闲 `smoke_stage1.py` 达标（`10.72s / 626MB`、`10.80s / 625MB`，`ast_check=PASS (34 files)`，`STAGE1_SMOKE=PASS`）
- [x] 文档收口与完整英文 `feat(...)` 提交推送完成
