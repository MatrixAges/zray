# Plan 535 — `FS-2b`: `Atomic<T>`, `MemoryOrder`, `AlignedSlice<T, Align>`, `PageRegion`, `spinLoopHint`

> 门禁口径：`--diagnosis-gate`（正式语言特性 + Tier-2 三阶段不动点晋升 `w535-stage3`）
> 当前固定 `stage0`：`.zig-cache/verification-tmp/w534-stage3/bin/zxc-bootstrap`（`12.63 MB`，SHA-256 `8778ce97fa7a2d181d6d2ae739721ed43de66396062ecc7ddc9063355848c8db`）
> 空闲隔离全冷 `zray -> bin` 基线（`copy_bytes.rx --no-cache`）：`13.84s` wall（`4.04s` user / `3.16s` sys）、`419.4 MB` peak RSS、`518 KB` 产物

## 目标

完整落地 `docs/zx_fs2_system_cabi_plan.md` 中 `FS-2b` 全部系统级内存与原子正式语言特性（前端解析/类型解析、语义/并发/内存序/纯度/仿射生命周期校验、规范化 IR、结构化 `genz` AST 与代码生成、正反例与多线程运行时测试），通过三阶段自编译不动点（`w535-stage2 == w535-stage3`）晋升新 `stage0`，保持 `<= 13.00 MB` 与稳态冒烟 `<= 12.0s / <= 1200 MB`。

## 并行轨道与严格互斥边界（`Workspace="inherit"`，`Model="inherit"`）

### Stage 1（2 轨并行）

- [x] **Track 1A — Core IR & TypeTable**（`--owns`: `packages/core/`）
    - 扩展 `TypeTable` `Kind`：`Atomic(13)`、`AlignedSlice(14)`、`PageRegion(15)`（同步 `root.zig` 与 `retained.zx` 校验）
    - 扩展 `ExpressionTable`：`ExpressionKind.SystemOp(39)` + `SystemOpKind(0..16)` 与编解码/子表达式/指纹/附加辅助函数
    - 扩展 `error_effects/expression/intrinsic.zx`：`AlignedSliceAlloc`/`PageRegionMap` -> `bit_out_of_memory`，`PageRegionCommit`/`AlignedSlice` 索引 -> `bit_index_out_of_bounds`
- [x] **Track 1B — Genz AST Nodes & Printer**（`--owns`: `packages/genz/src/node.zig`, `packages/genz/src/node/`, `packages/genz/src/ast/`, `packages/genz/src/printer/`）
    - 新增 `ExpressionsBuiltinName`：`AtomicLoad`、`AtomicStore`、`AtomicRmw`、`CmpxchgWeak`、`CmpxchgStrong`、`PtrFromInt`（如未存在）
    - 新增 `ExpressionsKind.AlignedConstSlice`（`[]align(<alignment>) const <element>`）并保持 `node.zig`/`ast_rows`/`printer` 严格 1:1 同步

### Stage 2（3 轨并行，Stage 1 完成后启动）

- [x] **Track 2A — Compiler Frontend, Semantics, Ownership, Canonical IR & Guards**（`--owns`: `packages/compiler/src/`, `packages/lint/src/semantic/`）
    - 类型解析：内建 `MemoryOrder` 枚举、`PageRegion`、`Atomic<T>`、`AlignedSlice<T, Align>` 及 `native_names` 排除
    - 调用/方法/属性：`spinLoopHint()`、`Atomic.init`、`.load/.store/.fetch*/.compareExchange*`（含内存序合法性矩阵与 reducer/updater 禁令）、`AlignedSlice.alloc/.asSlice/.len/[]`、`PageRegion.map/.commit/.release/.asAlignedSlice/.len`
    - 效果与所有权：`has_effect`/`scan_body` 标记原子与页区操作为副作用；`ownership/` 仿射 move 保护 `PageRegion`（防 use-after-release、双释放、`copy`、任务捕获）与禁 `copy(atomic)`
    - 规范化 IR、语义缓存、后端 `type_shards/source/push_expr.zx` 与硬件/验证/常量折叠旁路保护
- [x] **Track 2B — Genz Analysis, Runtime & Codegen**（`--owns`: `packages/genz/src/analysis/`, `packages/genz/src/zx/`）
    - 类型发射：`Kind.Atomic` -> `std.atomic.Value(T)`、`Kind.AlignedSlice` -> `[]align(A) const T`、`Kind.PageRegion` -> 条件生成 `zx.PageRegion`（`std.heap.PageAllocator.map/unmap`，仅在程序使用时输出）
    - 局部 `var` 绑定与可变 `*std.atomic.Value(T)` 参数传递（排除 `*const` 借用）
    - `ExpressionKind.SystemOp`、`Length`、`Index` 结构化降级与唯一性/IR 遍历同步
- [x] **Track 2C — FS-2b 正反例与运行时测试**（`--owns`: `packages/test/`）
    - 新建 `packages/test/tests/ergonomics/fs2b_system_memory_test.zig` 并接入 `test-fs2b` 与 `test_step`
    - 覆盖多线程竞争、`Atomic` 全方法、`spinLoopHint`、`AlignedSlice` 对齐、`PageRegion` 映射/提交/释放/零尺寸/越界与全量编译期反例

## Stage 3（主控串行集成与验收）

- [x] 格式化与首轮构建：`compiler` + `test-fs2b` + `test-ergonomics` + `test-ownership-contracts`
- [x] 三阶段清缓存自编译：`w535-stage1 -> w535-stage2 -> w535-stage3`（SHA-256 逐字节一致且 `<= 13.00 MB`）
- [x] 3 轮隔离 `smoke_stage1.py`（`<= 1200 MB / <= 12.0s / <= 13.00 MB`）
- [x] 全量回归：`compiler`、`pkgs`、`cli`、`test-fs2b`、`test-ergonomics`、`test-ownership-contracts`、`test-standard-resources`、`test-toolchain`
- [x] `unref == 0`、`format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --diagnosis-gate --check-serve`
- [x] 固定 `w535-stage3`、更新文档、英文 `feat(...)` 提交（禁含 `Wave`/`wave`）并推送
