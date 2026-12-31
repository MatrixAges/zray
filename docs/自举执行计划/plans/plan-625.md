# Plan 625 — `DX-61` 收敛 `emit` 热路径耗时与统一纯 ZX `extraRootTypes`（修订版）

> **前置基准**：`HEAD = 97a60203c` · Pinned `stage0` = `w624-stage3` (`17,551,008 B`, SHA-256 `08db2756c6264f90daa48a96960c9259726f791cadae7e96a38262abefaac2c3`)
> **根因定位（`ZXC_PROFILE=1` + ABI 结构体对比）**：`06b_funcs_done` 占 `emit` 67%（`5,168ms`）；自上轮修改将**全部** `program.functions.output_types` 无条件纳入 `borrowing/collect.zx` `hard_roots` 后，导致 `ProgramContext` 等大只读结构体在 `execution` 驱动状态（`FunctionLoopState`、`EntryLoopState` 等）失去 `entry_readonly` `*const` 借用而被按值整份拷贝；同时 `last_assign_index.zx`/`ScanRange`/`has_assign` 预扫描引入净负收益。

## 已完成保留轨道

- [x] **已保留 Track 1 (`contains_borrowed.zx`)**：O(1) 叶节点快路径 + 至多 32 个复合节点惰性 `visited` 去重（保留 `DX-51` 安全性）。
- [x] **已保留 Track 3 (`types/definitions/` + `build_abi_input.zx` + `modules.zig`)**：7 源根类型统一由纯 ZX `collect_root_types.zx` 直接在 `seen: bool[]` 标位去重，彻底删除 `modules.zig` 中的 Zig `fn extraRootTypes(...)`。

## 修订并发轨道（3 条严格互斥 `--owns` 并发轨道）

- [x] **轨道 A (`--owns packages/genz/src/analysis/state/select.rx,packages/genz/src/analysis/state/borrowing`)**：
    - [x] `select.rx` 与 `borrowing/plan.rx` 向 `collect.zx` 透传 `local` 与 `grows`。
    - [x] 新增 `borrowing/regular_outputs.zx`：通过静态调用图 + `growthBody` 工作表仅把“非增长/外部/非本地元调用链”可达的 `regular` ABI 函数返回值加入 `hard_roots`（保持 `DX-51` 不退化，同时恢复增长型 `callValue` 驱动栈内 `ProgramContext` 等大只读结构体的 `*const` 借用）。
- [x] **轨道 B (`--owns packages/genz/src/printer/simplify`)**：
    - [x] 移除零收益的 `last_assign_index.zx`、`named_candidate.zx`、`ScanRange` 与 `block_plan.zx` `has_assign` 预扫描，恢复 `Range[]`。
    - [x] 保留高命中 O(1) 优化：`synthetics: Set<string>`、`synthetics.is_not_empty` 前置判断、`decodeUtf8` 按需门控、`!s.omitted[i] && !no_inline`、空 `pure`/`positions`/`forwarded`/`aliases` 门控与 `i.is_not_zero` 跳过。
- [x] **轨道 C (`--owns packages/test/tests/ownership/zc2_borrowing_test.zig`)**：
    - [x] 保持既有 `ZC-2` 与 `DX-51` 回归测试一字不动，新增 `"DX-61"` 测试验证增长型 `State` 驱动经 `callValue` 调用返回含只读 `ProgramCtx`（宽度 ≥ 8）的内部 helper 时仍保持 `ctx: *const ` 零拷贝借用且循环/helper 内无 `state_reference_` 分配。

## 串行收口验收（主控执行）

- [x] `w625-stage1` 构建 + `packages/test` 目标套件（`test-cz1`、`test-zc-zero-copy`、`test-ownership-contracts`、`test-module-generation`、`test-library-link`、`test-types-sharding`、`test-midend-opt`）全部通过。
- [x] `w625-stage2 == w625-stage3` 三阶段固定点一致（`17,534,528 B`，`-16,480 B`）+ 确认 `execution/types` 中 `FunctionLoopState`/`EntryLoopState` 恢复 `program: *const val_l2wfjkgd` + 3× 空载 `smoke_stage1.py`（`emit`: `7419/7415/7393ms`, avg `7409ms <= 7450ms`; `wall`: `10.56/10.59/10.55s`, avg `10.57s <= 10.60s`）+ `main` `p0` 体积对照（`23,257,074 B`）+ 全仓仅留一份纯 ZX `extraRootTypes`。
- [x] `packages/compiler`（`test` & `-p0`）/ `packages/pkgs`（`zig build`）/ `packages/cli`（`test` & `ReleaseSmall`）/ 根 `zig build` / `format:check` / `test:rules` / `zxc lint` 全绿，缓存瘦身，勾选 `[x] DX-61`，编写 `wave-625.md` 与 `HANDOFF.md`，过审并提交推送。
