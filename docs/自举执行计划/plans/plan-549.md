# Plan 549: `M2-b` (`items.parallelMap`) + `M3`（方案 B `"c:"` E2E 测试）+ `M4-轻`（泛化 `<Provider>` 单态化）

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `M2`（下半段 `M2-b`，完成后勾选 `M2`）、`M3`（方案 B 补齐 `"c:"` + `translate-c` E2E 测试，完成后勾选 `M3`）、`M4`（`M4-轻` 泛化 `<Provider>` 单态化引擎并继续拒绝 `M4-b`，完成后勾选 `M4`）。至此 `M1..M6` 全部收口。
> 门禁：`--diagnosis-gate`（纯语言/编译器能力 + 测试里程碑）；晋升三阶段逐字节不动点 `w549-stage3`。

## 一、设计规格与核心边界

1. **`M2-b`：编译器内建动态数据并行 `items.parallelMap(...)`**
    - 语法：`items.parallelMap(item => expr)` 与 `items.parallelMap((item, index) => expr)`（`items: T[]`，返回 `U[]`，错误集与 `.map` 一致）。
    - 编译期纯净与线程安全校验：回调体严禁访问 `<State>` 或调用有副作用能力（`std:fs`/`std:http`/`std:process`/`std:log` 等）；捕获变量、元素与返回类型严禁包含不可共享句柄（`PageRegion`/`Task`/`Atomic`）。
    - `Core IR`：`TransformKind.ParallelMap = 6`（`ir_version: 45 -> 46`），`error_effects` 标记 `OutOfMemory` 并透传回调错误集。
    - `genz` 结构化运行时（零 `RawCode`/零模板，仅当程序使用 `parallelMap` 时按需发射，并同步启用 `zx_abi.zx.Arena`）：
        - `zx.parallelMap(In, Out, Ctx, Err, allocator, items, ctx, work)`：空/单元素走零线程快路径；多线程路径采用原子游标动态块窃取（work-stealing），主线程参与计算，每个 worker 持独立可复用 `zx.Arena`（每元素 `reset(65536)` 复用 1 KiB 内联快路径），对非线程安全父分配器使用轻量自旋 `SyncedAllocator` 保护持久化结果分配，纯值输出直写互不重叠的 `out[i]` 零锁竞争；所有子线程在返回前统一 `join()` 并安全传播首个错误。
2. **`M3`（方案 B 闭环）：`"c:"` + `translate-c` 端到端测试**
    - 336L 废弃 `packages/napi` 死代码与 159L `declarations.zig` 纯 ZX 迁移已完成；本波补齐真实 C 头文件经 `zxc` 内置 `translate-c` 管线编译并执行原生二进制的正反例端到端测试（保留 185L `packages/napi/src/api.zig`）。
3. **`M4-轻`：泛化 `<Provider>` 调用图单态化引擎**
    - 移除 `packages/compiler/src/rx/analysis/context/validate_cap_provider.zx:78-101` 的 19 项硬编码 `std` 能力白名单，改为由 `ahead.zig`/`cap_rewrite.zig` 动态汇总项目内已声明的全部能力名（含用户自定义 `export capability` 与 `std` 声明能力）并传入 `RxPlanCapRewrite` 校验。
    - 补齐用户自定义 `export capability` 多实现同应用静态单态化（含传递调用链 `A -> B -> C -> cap.op`、未调用分支合法性与未知能力/签名不匹配负例）端到端测试；继续拒绝通用 `comptime`/`@typeInfo` 反射（`M4-b`）。

## 二、互斥执行轨道与任务清单

### Stage 549-A：Core IR（1 轨先行）

- [x] **Track 0（OWNS: `packages/core/**`）**
    - `packages/core/interfaces/memory/function_descriptors.d.zx`、`packages/core/src/ir.zig`、`packages/core/src/expression_table/{model.zig,decode/transform_kind.zx,encode/transform_kind.zx}` 追加 `TransformKind.ParallelMap = 6` 并更新 `Validation.structure` 上界
    - `packages/core/src/error_effects/expression/intrinsic.zx` 将 `TransformKind.ParallelMap` 纳入 `bit_out_of_memory`
    - `packages/core/src/root.zig` 将 `ir_version` 由 `45` 升至 `46`

### Stage 549-B：M2-b / M3 / M4-轻（3 轨严格互斥并行）

- [x] **Track 1（`M2-b` Compiler ZX — OWNS: `packages/compiler/src/zx/**`）**
    - `analyzer/expressions/calls/const.zx`、`traversal/calls/{target,transform_target}.zx`、`traversal/transforms/enter.zx`、`collections/{model,hints,lower,parallel_map.rx,parallel_map/*,callback/finish}.zx` 支持 `items.parallelMap(x => ...)` 与 `items.parallelMap((x, i) => ...)`，实施纯净性/无 State/无不可共享句柄校验并降级为 `TransformKind.ParallelMap`
    - `ir/canonical/expressions/{validation/ranges.zx,rules/transform.zx}` 与 `ownership/` 更新 `TransformKind.ParallelMap` 校验与所有权规则
- [x] **Track 2（`M2-b` Genz Runtime/Lowering + Test — OWNS: `packages/genz/**`, `packages/test/tests/ergonomics/m2b_parallel_map_test.zig`）**
    - 新增结构化 AST 运行时 `packages/genz/src/analysis/parallel_map_runtime/` 并在 `types/definitions/` 按需发射 `zx.parallelMap`（同步联动 `arena_runtime/program_needs_arena.zx`）
    - 在 `zx/functions/scope.zig`、`zx/expressions/evaluate.zig`、`analysis/uniqueness/` 与 `analysis/transform/` 落地 `TransformKind.ParallelMap` 降级与只读观察所有权语义（支持借用切片入参零冲突、worker 复用 `zx_scratch_allocator`）
    - 新增 `packages/test/tests/ergonomics/m2b_parallel_map_test.zig`（正例：空/单元素/大批量/字符串与结构体分配/双参 `(x, i)`/错误传播/工作区复用；反例：禁止 State/有副作用能力/`PageRegion`）
- [x] **Track 3（`M3` Plan B E2E + `M4-轻` `<Provider>` 泛化 — OWNS: `packages/compiler/src/rx/**`, `packages/test/tests/ergonomics/m3_c_translate_test.ts`, `packages/test/tests/ergonomics/m4_provider_monomorphization_test.zig`）**
    - `M4-轻`：更新 `rx/analysis/project/mixed/{ahead.zig,cap_rewrite.zig}` 与 `rx/analysis/context/{cap_rewrite_model,cap_step_call,validate_cap_provider}.zx`，移除硬编码 19 项 std 白名单改用动态已声明能力表，补齐 `packages/test/tests/ergonomics/m4_provider_monomorphization_test.zig`
    - `M3` 方案 B：新增 `packages/test/tests/ergonomics/m3_c_translate_test.ts`，以真实 `zxc` 端到端测试 C 头文件经 `translate-c` 编译运行及损坏头文件错误诊断

### 串行集成与验收（主控执行）

- [x] 将 `test-m2b`、`test-m3`、`test-m4` 接入 `packages/test/build.zig` 并完成三阶段自编译不动点（`w549-r1 == w549-r2 == w549-stage3`，`ReleaseSmall`，SHA-256 `031a66075f7a5c7671fa85b74cac32a999e3fb78f00da7ea2a95ebe20c2b387b`）
- [x] 刷新 `packages/cli/zig-out/bin/zxc` 并跑通 `test-m2b`（`6/6`）、`test-m3`（`2/2`）、`test-m4`（`4/4`）、`test-m2a`、`test-fs2b`、`test-fs2c`、`test-ergonomics`、`test-m5-dx11`、`test-ownership-contracts`、`test-loop-string-copy`、`test-generators-cursor`、`test-dx46`、`test-state`、`test-throw`、`packages/compiler zig build test -j2 -Dgenerated-partitions=0`、`doc_examples_drift_test.ts`（`28/28`）
- [x] 独立隔离运行 `smoke_stage1.py --bin .zig-cache/verification-tmp/w549-stage3/bin/zxc-bootstrap --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0`（`wall=11.77s`, `max_rss=409MB`, `bin=13.26MB`, `STAGE1_SMOKE=PASS`）
- [x] 全仓 `format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin .zig-cache/verification-tmp/w549-stage3/bin/zxc-bootstrap` 全绿，勾选 `todos_self_hosted.md` `M2`/`M3`/`M4`（及总览表 `M1..6` `[x]`），固定 `w549-stage3`，更新文档并全量提交推送
