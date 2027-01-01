# Plan 729 — `DX-110` + `DX-126` + `DX-102` 前端无符号窄化静态区间证明、`State` 结构体 `mut` 布局收敛与测试构建 `.strip` 统一

## 目标与范围

聚焦 3 项零生产 Zig 膨胀的编译器能力、代码生成修复与测试构建稳健性收口（`PROD_ZIG = +0/-0`）：

1. **`DX-110`（前端预算受控的无符号位宽/掩码静态区间证明 + `.try_u32.or_zero` / `.try_u16.or_zero` 清理）**：
    - 在 `packages/compiler/src/zx/analysis/analyzer/expressions/` 新增有界深度（`depth <= 10`）无符号上界/掩码证明器 `prove_unsigned_narrow.zx` 并接入 `coerce.zx`（及作用域绑定透传 `traversal/{coercion,scopes/binding,scopes/branch_finish}.zx`）：当 `actual` 为无符号整数（`u16`/`u32`/`u64`）、`expected` 为更窄无符号整数（`u8`/`u16`/`u32`）且静态上界 `<= maximum(expected)`（覆盖整数字面量、`Widen`/`IntTrunc`/`BoolToInt`/位计数一元运算、不可变 `const` 符号溯源、`a & b`、`a >> k`、`a % b`、`a | b`/`a ^ b`、有溢出检查的 `a + b`/`a - b`/`a -| b`/`a * b`/`a / k`/`a << k` 及 `Conditional`/`Scope`）时，自动发射 `UnaryOperator.IntTrunc` 安全窄化；未证窄化维持原有 `type_mismatch` 报错。
    - 在 `packages/compiler/tests/language/{positive,negative}_semantics_test.zig` 补齐正反例测试。
    - 在 `packages/kit/src/` 抽取 `persistent_map/chunk_at.zx` 与 `persistent_set/chunk_at.zx` 删除 8 份重复私有 `chunkAt` 并清零 `kit` 全部 14 处 `.try_u32.or_zero`（`chunk_at` 与 `history/` 直走静态区间证明，`heap/` 不可证运行时长度改走 `integers.narrow`）；在 `packages/std/src/bitset/` 将可证位掩码/右移/字面量/区间差直走静态窄化并将不可证项改走 `integers.narrowShort`/`integers.narrow` 清零静默 `.try_u*.or_zero`；在 `packages/genz/src/analysis/owned_ref/{emit_dispose,emit_overwrite}.zx` 直接保持 `types.first`/`types.second` 的 `u32` 类型避免先拓宽 `u64` 再 `.try_u32.or_zero`（兼容当前 `stage0`）。
2. **`DX-126`（修复 `createState<S>` 结构体 `S` 与 `mut S` 列表下标原地写的 `typ_*`/`val_*` 布局冲突）**：
    - 从 `packages/genz/src/analysis/state/roots.zx` 剥离无条件 `stores.types` 装箱，新增 `packages/genz/src/analysis/state/store_boxed.zx` 并在 `select.rx` 接入：对 `stores.types` 可达类型执行访问去重 BFS，保留含列表且被 `mut` 路径写入/投影（`aggregate && has_list[id] && mut_owned[id]`）的结构体/元组为非装箱 `val_*`（同时继续标记其非 `mut_owned` 子类型为 `typ_*`，对无 `<State>` 程序 `O(1)` 早退）。
    - 将 `packages/genz/src/analysis/store/transaction/resolve_types.zx` 的 `zx_pending` 槽位类型显式固定为 `Representation.AbiType`（`?typ_S`），与 `RootCell`（`*typ_S`）、`promote` 及 `StoreGet` 对齐。
    - 在 `packages/genz/src/analysis/statements/emit/{apply_store_write.zx,run.rx}` 中当 `state_active && Property.Represented` 为真时对 `StoreSet` 右值执行 `StateValueMode.Layout`（`val_S -> typ_S`）转换后再写入 `pending.slot_i`，并递增 `packages/compiler/src/backends/zig/fingerprint/const.zx` 至 `zxc.zig.input.v146`。
    - 在 `packages/test/tests/state/runtime_e2e_test.ts` 新增 `createState<Deque<T>>` 顶层与嵌套结构体 + `useState` + `copy(snap)` + `pushBack`/`pushFront`/`popFront`/`popBack`/`clear` 扩容与原地写端到端回归用例。
3. **`DX-102`（收敛 `packages/test/build/` 直调 `b.addTest` 至 `consolidate` `.strip` 对齐）**：
    - 在 `packages/test/build/consolidate.zig` 增补 `addTestExecutable` 与 `applyStrip` 辅助并由 `addTestRun` 统一委托；分两阶段将 `packages/test/build/*.zig` 中全部未设 `.strip` 的直调 `b.addTest(...)` 收敛至 `consolidate.addTestRun` / `consolidate.addTestExecutable`（保留 `frontend.zig` `.filters` 及 `simd_vectors.zig`/`writable_buffers.zig` `.use_llvm` 特有选项并同步应用 `applyStrip`）。

## 共享辅助函数唯一归属（`AR-31`）

- `packages/compiler/src/zx/analysis/analyzer/expressions/prove_unsigned_narrow.zx`、`packages/kit/src/persistent_{map,set}/chunk_at.zx`：唯一归属 **轨 A**。
- `packages/genz/src/analysis/state/store_boxed.zx`：唯一归属 **轨 B**。
- `packages/test/build/consolidate.zig`（`addTestExecutable` / `applyStrip`）：唯一归属 **轨 C**。

## 严格互斥并发轨道（`--owns`）

- [x] **轨 A（`DX-110` 前端无符号窄化证明与 `.try_u*` 清理）** — `--owns`:
    - `packages/compiler/src/zx/analysis/analyzer/expressions/`
    - `packages/compiler/tests/language/`
    - `packages/kit/src/persistent_map/`
    - `packages/kit/src/persistent_set/`
    - `packages/kit/src/history/`
    - `packages/kit/src/heap/`
    - `packages/std/src/bitset/`
    - `packages/genz/src/analysis/owned_ref/`
- [x] **轨 B（`DX-126` `<State>` 结构体 `mut` 列表下标写布局修复）** — `--owns`:
    - `packages/genz/src/analysis/state/`
    - `packages/genz/src/analysis/store/transaction/`
    - `packages/genz/src/analysis/statements/emit/`
    - `packages/compiler/src/backends/zig/fingerprint/const.zx`
    - `packages/test/tests/state/`
- [x] **轨 C（`DX-102` `packages/test/build/` `b.addTest` `.strip` 收敛，分 `[a-m]` / `[n-z]` 两步执行）** — `--owns`:
    - `packages/test/build/`

## 串行集成与验收步骤（主控执行）

- [x] 根构建 `zig build`、`packages/compiler` 单测、`packages/cli` 单测、`test-kit-*`、`test-standard-bitset`、`test-state`、`test-zx-import-order` 全绿。
- [x] 因涉及前端语义放行（`DX-110`）与 `genz` 布局生成（`DX-126`），跨独立冷 `--cache-dir` 执行三阶段自编译 `stage0 -> stage1 -> stage2 -> stage3`，确认 `stage2 == stage3` 逐字节一致并晋升 `w729-stage3`，空载测量 `smoke_stage1.py`、7 清单 `unref == 0`、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`。
