# Plan 552: `SH2-B` + `SH2-E` 自举主线首批整文件吸收（`system_op.zig` + `parallel_map.zig` + `c_abi_exports.zig` 全迁纯 RX/ZX 并物理删除）

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `SH-2.1`（`SH2-B`: `expressions/{system_op,parallel_map}.zig`）+ `SH-2.2`（`SH2-E`: `c_abi_exports.zig`），视生产 `.rx`/`.zx` 新增行数在同工作树按需衔接 `SH1-C`（`dsl`/`syntax_adapter`）或 `SH2-B` `operand.zig` 达成 `--wave-gate`（生产 `.rx`/`.zx` 新增 `>= 3,000` 行且有效新增 `>= 1,500` 行，零注水、零新 `op_switch`）。
> 门禁：`--wave-gate`；验收三阶段自编译逐字节不动点（`w552-stage1 == w552-stage2 == w552-stage3`）、空闲隔离连续 3 次 `smoke_stage1.py <= 11.4s`（`<= 12.0s` 硬红线 / `<= 1200 MB` RSS）、全套回归（含 `test-m2a` / `test-m2b` / `test-fs2b` / `test-fs2c` / `test-m4` / `test-m3` / `compiler test` / 文档漂移）、`REPO_RULES=PASS` 与 `AUDIT=PASS`。

## 一、迁移范围与架构约定

1. **`SH2-B` `packages/genz/src/zx/expressions/system_op.zig`（752L → 整文件 `git rm`）**
    - 全部 26+ 项 `SystemOpKind`（`Atomic*`、`AlignedSlice*`、`PageRegion*`、`FixedArray*`、`spinLoopHint`）降级逻辑整体迁入 `packages/genz/src/analysis/expressions/system_op/` 纯 ZX，通过既有 `LowerParallel`（`tasks/parallel/execute/run.rx`，在 `value_mode` 之前拦截 `ExpressionKind.SystemOp`，零新 `<Case>`、`op_switch == +0`）多操作数游标按需请求子表达式与 `materializeType(frame, id, StoredType.AbiType)`，并经 `publishAstRows` 发布结构化 AST（严守零 `RawCode`/零模板，保留 `sourceFlags.in_place` `@compileError`、`copyForwards`/`copyBackwards` 重叠安全分支及 `uses_allocator`/`serial` 效应）。
2. **`SH2-B` `packages/genz/src/zx/expressions/parallel_map.zig`（389L → 整文件 `git rm`）**
    - 全部 `TransformKind.ParallelMap` 降级逻辑整体迁入 `packages/genz/src/analysis/parallel_map/` 纯 ZX + `tasks/parallel/execute/parallel_map/`，复用既有 `LowerParallel` 游标与 `HostAction.ParallelMapWorker` / `HostReply.ParallelMapBody` 协议：完整保留 `target`/`ctx` `StateValueMode.Layout` 转换、worker 7 项状态/ABI 标志清零与 `__zx_pm_{item,idx,ctx}` 绑定、模块级 `__zx_pm_work_{auxiliary_base}` 声明发布（经 `publishAstRows({ declaration })` 写入 `task_declarations`）、`zx_abi.zx.parallelMap` / `zx.parallelMap` `try` 调用与 `StateValueMode.Value` 回转。
3. **`SH2-E` `packages/genz/src/zx/c_abi_exports.zig`（579L → 整文件 `git rm` 或极薄队列桥接）**
    - 将全部 `export extern "c"` 包装函数与原生 C-ABI 桥接的 AST 构造（`emitNativeWrapper`、`emitWrapper`、C 参数/返回值类型与结构体字段编解码、`findFunctionSig` 及 arena 分配决策）迁入 `packages/genz/src/analysis/module/workflow/execute/c_exports/` 纯 RX/ZX，挂载于既有 `LowerEntryDeclarations` 路径（零新 `<Case>`、`op_switch == +0`），同步瘦身/吸收 `c_abi_exports.zig` 并保持 `test-fs2c` 100% 逐字节等价。

## 二、Stage 552-A 严格互斥 3 轨并发清单（`Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`）

- [x] **Track 1（`SH2-B`: `system_op` 纯 ZX 降级 — OWNS: `packages/genz/src/analysis/expressions/system_op/**`, `packages/genz/src/ast/context/**`）**
    - 实现纯 ZX 多操作数游标 `model.zx`、`advance.zx` 与全部 `SystemOpKind` 结构化 AST 发射模块（按域拆分为 `atomic.zx`、`aligned_slice.zx`、`aligned_slice_copy.zx`、`page_region.zx`、`fixed_array.zx`、`emit.zx` 等，每个文件严格 `<= 360` 行、通过 `zxc format` 与 `zxc lint`）
    - 仅在 `packages/genz/src/ast/context/` 按需补齐 `branch.zx` / `error_value.zx` 并在 `index.zx` 导出，不修改既有导出签名
- [x] **Track 2（`SH2-B`: `parallel_map` 纯 ZX 降级 — OWNS: `packages/genz/src/analysis/parallel_map/**`）**
    - 实现纯 ZX `model.zx`、`prepare.zx`、`advance.zx`、`worker_decl.zx`、`emit_call.zx`、`finish.zx`，完整覆盖 `parallel_map.zig` 全部语义与边界条件，通过 `zxc format` 与 `zxc lint`
- [x] **Track 3（`SH2-E`: `c_abi_exports` 纯 RX/ZX 吸收 — OWNS: `packages/genz/src/analysis/module/workflow/execute/**`, `packages/genz/src/zx/c_abi_exports.zig`, `packages/genz/src/zx/module/execution/frame.zig`）**
    - 将 `c_abi_exports.zig` 全部 AST 构造、C-ABI 类型转换、原生包装发射与队列驱动吸收至 `packages/genz/src/analysis/module/workflow/execute/c_exports/**` 并接入既有 `LowerEntryDeclarations`（`op_switch == +0`），物理 `git rm packages/genz/src/zx/c_abi_exports.zig`

## 三、主控串行集成、补量（如需）与全量验收

- [x] 主控接入 `tasks/parallel/execute/{model.zx,run.rx,system_op/run.rx,parallel_map/run.rx}` 与 `packages/genz/src/zx/expressions/evaluate.zig`，物理 `git rm packages/genz/src/zx/expressions/{system_op,parallel_map}.zig`
- [x] 核查 `audit_wave.py --base HEAD --wave-gate` 工作量（生产 `.rx`/`.zx` 新增 `+3,565` 行、有效新增 `+2,317` 行，`PROD_ZIG NET=-1,648 / DEL_FILES=3`，一次达标无需额外补量）
- [x] 串行执行三阶段自编译不动点（`w552-stage1 == w552-stage2 == w552-stage3`，`ReleaseSmall`）、刷新 `packages/cli/zig-out/bin/zxc`
- [x] 跑通全套 14 组 `packages/test` 套件（重点验证 `test-m2a`、`test-m2b`、`test-fs2b`、`test-fs2c`、`test-m3`、`test-m4`）+ `packages/compiler zig build test` + `doc_examples_drift_test.ts`
- [x] 空闲隔离连续 3 次运行 `smoke_stage1.py --bin .zig-cache/verification-tmp/w552-stage3/bin/zxc-bootstrap --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0` 验证稳态 `<= 11.4s`（实测 `11.28s / 11.27s / 11.24s`，均值 `11.26s`，`416–418 MB`）
- [x] 跑通 `format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin ...`，更新 `todos_self_hosted.md`、`wave-552.md`、`HANDOFF.md` 并全量提交推送
