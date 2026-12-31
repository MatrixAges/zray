# Plan 632 — `MVS-6` 编译器性能与临时缓冲安全性 + `DX-64` 全量清零

> 严格遵守 `AR-31`（仅改 `packages/genz`、`packages/lint`、`packages/test` 与计划/文档，不改 benchmark 源码，不改生产 Zig，`PROD_ZIG: +0 -0`）；全部子代理均 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`、`--owns` 严格互斥、严禁子代理跑 `zig build`、完成后立即清理。

## 并发执行轨道（严格互斥 `--owns`）

- [x] **轨道 1 (`--owns packages/genz/src/analysis/uniqueness/order/callee_allocates.zx, packages/genz/src/analysis/facts/{collect,collect_part}.rx, packages/genz/src/analysis/map_runtime/declarations/mutate/{set,set_fast,set_fast_exprs,get_or_put_fast,get_or_put_exprs}.zx`) — `callee_allocates` (`MutProject` + `mut_masks`) 与 `zx.Map` 内联多组探测**：
    - [x] 在 `callee_allocates.zx` 新增 `mut_masks: u32[]`，在 `flags.eligible[r]` 排除 `has_mut_param` 函数（保留扫描与传参依赖供非 `mut` 调用方使用），并在 `expressionAllocates` 补充 `ExpressionKind.MutProject => exprs.rhs[row].is_not_zero`。
    - [x] 在 `facts/collect.rx` 与 `facts/collect_part.rx` 的 `callee_allocates` 调用补传 `"mut_masks"`。
    - [x] 将 `map_runtime` `setWithCap`（`set.zx`/`set_fast.zx`/`set_fast_exprs.zx`）与 `getOrPutDefaultEntry`（`get_or_put_fast.zx`/`get_or_put_exprs.zx`）的单组快路径升级为内联三角探测循环，避免溢出桶跌落 `noinline` 慢路径。
    - [x] 对自管文件运行 `./zig-out/bin/zxc format --write`、`./zig-out/bin/zxc lint` 与 `git diff --check`。

- [x] **轨道 2 (`--owns packages/genz/src/analysis/uniqueness/owned/`) — `DX-64(1)&(2)`：`ir_lookup` 统一反查与 4 个近 360 行文件拆分**：
    - [x] 在 `ir_lookup.zx` 新增 `ScopeBindingByRhs({ table: Expressions, live?: bool[], rhs: u32 })`，复用 `decodeOptional` 并保留匿名 `none_id` 绑定 `fail-closed` 守卫；让 `drop_mut_safe.zx` 复用 `irLookup` 并移除平行反查。
    - [x] 将逼近 `360L` 的 `drop_iter.zx`（`357L`）、`drop_scope_safe.zx`（`351L`）、`drop_target_origin.zx`（`348L`）、`drop_target_step.zx`（`345L`）按内聚子职责拆出同级辅助模块，确保 `owned/` 所有文件 `<= 330L`。
    - [x] 对自管文件运行 `./zig-out/bin/zxc format --write`、`./zig-out/bin/zxc lint` 与 `git diff --check`。

- [x] **轨道 3 (`--owns packages/lint/src/syntax/style/{model,statement,children}.zx, packages/lint/src/syntax/style/shortcut/{model,collect,null_check}.zx, packages/test/tests/ownership/bt17_memory_model_test.zig`) — `DX-64(3)` `O(1)` 豁免标记与 `bt17` 回归测试**：
    - [x] 在 `style/model.zx`、`statement.zx`、`children.zx` 与 `shortcut/{model,collect,null_check}.zx` 透传并隔离 `mut_bind_rhs?: bool`，消除 `null_check.zx` `O(N*S)` 线性扫表，同时确保 `children.zx` 与 `Kind.Pipeline` 清空该标志防止内层子表达式误豁免。
    - [x] 在 `bt17_memory_model_test.zig` 新增 2 项端到端测试：标量返回的循环内 `internBatch`（验证 `zx_iteration_allocator` + `rewindRetainingCapacity()` 与有界峰值内存）与带 `mut` 形参的 `insertMut`（验证不分配入 `zx_iteration_allocator` 且 `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` 零损坏）。
    - [x] 对自管 `.zx` 运行 `zxc format --write`/`zxc lint`，对 `.zig` 运行 `zig fmt`/`zig ast-check` 与 `git diff --check`。

## 串行验收与收口（主控执行）

- [x] 3 轨完成后立即 `kill` 清理全部子代理（`manage_subagents(Action="list")` 归零），确认 `git diff --stat` 与 `PROD_ZIG: +0 -0`。
- [x] **集成根因修复 1 (`eligible_non_atomic.zx`)**：将 `packages/genz/src/analysis/state/borrowing/eligible_non_atomic.zx` 中依赖类型表 ID 顺序的 `child_index >= parent_index` 改为基于祖先栈 `st.indices` / `ancestors.some(...)` 的规范环检测，消除 `TargetStepQuery` 类 union 随类型 intern 顺序改变 `*const T` 参数 ABI 的问题，并清理 `bootstrap-functions` 陈旧缓存。
- [x] **集成根因修复 2 (`intrinsic.zx`)**：在 `packages/core/src/error_effects/expression/intrinsic.zx` 为 `ExpressionKind.MutProject`（`rhs != 0`）补齐 `bit_out_of_memory`，确保纯通过 `mut v = m.get(k) ?? default` 分配的标量返回函数不再被误判为无分配（修复 `interner_100k` 无法接入 `zx_iteration_allocator` 的根因）；同步修正 `bt17_memory_model_test.zig` Test 2 的 `insertMut` 返回标量值 `const next = slot + 1; slot = next; return next`。
- [x] **集成根因修复 3 (`cross_arena.zx`)**：放宽 `packages/genz/src/analysis/uniqueness/order/placement/cross_arena.zx` 中 `ExpressionKind.Call` 的父节点阻断条件为 `has_storage[p] || use != Use.Read`，使仅以只读方式借用外层容器并返回标量的调用不再阻塞外层容器的迭代复用。
- [x] 从 pinned `stage0` (`w630-stage3`) 完成三阶段自举（`w632-stage1` -> `w632-stage2` -> `w632-stage3`），验证 `stage2 == stage3` 字节/SHA-256 完全一致，并使用 `w632-stage3` 重建 `packages/compiler`、`packages/pkgs`、`packages/cli` 与根 `zig build`。
- [x] 在 `packages/test`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）跑通 `test-bt17`（常规 + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`）、`test-map-set`、`test-mut`、`test-shortcut-lint`、`test-ownership-contracts`、`test-zc-zero-copy`、`test-function-updates`、`test-m2a`、`test-rt-debug`、`test-state`、`test-cz1`。
- [x] 使用 `w632-stage3` 跑 3 次空载 `scripts/smoke_stage1.py`（`<= 12.0s / 1200MB` 且 `ast_check=PASS`）。
- [x] 在空载下清缓存重跑独立 `run_bench.py --zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`，核实 `interner_100k` RSS、`map_insert_u64` 等指标并确保 `failures=0`、`checksum_mismatches=0`、`golden_mismatches=0`。
- [x] 运行 `test_repo_rules.py`、`zxc format --check`、`zig fmt --check`、`zxc lint`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`）；更新 `.cleanup-keep`、`docs/todos_self_hosted.md`（勾选 `DX-64`）、`plan-632.md`、`wave-632.md`、`HANDOFF.md`，检查 `AGENTS.md` 健康日期，全量提交并推送。
