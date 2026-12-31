# Plan 718 — `DX-123` + `KIT-6P`（统一语义内联安全性判据、`origins.zx` 共享 `unwrapScopes` 与仅反向边重扫、`Arena.resize` 单次 `sizeClass` 去重）

## 1. 背景与目标

响应 `2026-12-31 05:03` 行为健康诊断与 [todos_self_hosted.md](../../todos_self_hosted.md) `DX-123`（协同 `KIT-6P`）：

1. **统一 `entry/const.zx` 与 `entry/inlined.zx` 语义内联安全性判据（终结逐轮上调 `maximum_*_expressions` 魔法数）**：
    - 移除 `entry/const.zx` 中围绕单基准反复微调的 `maximum_loop_leaf_expressions` 与 `maximum_mut_leaf_expressions`，保持单一结构上限 `maximum_body_expressions = 320` 与 `maximum_scalar_expressions = 160`（消除 `ExpressionKind.Object` 字段数在 `expr_len` 之上的二次重复累加，消除 `inlined.zx:80` 对 `Kind.Tuple` 多参循环核提前按 `160` 截断的冲突）。
    - 将 `packed_loop_abi` 由 `Kind.Tuple || (wide && scan.has_switch)` 收敛为通用 ABI 代价判据 `input_kind == Kind.Tuple || wide`（无需 `scan.has_switch` 特判，同时严格保持单标量 `cz1/loop_leaf.zx` `bitLength(u64)` 与双字段指针借用 `MVS-5` `score(Data)` 不强制内联）。
    - 在 `uniqueness/order/callee_allocates.zx` 纳入 `mut` 形参函数的堆分配传播并在 `uniqueness/order/placement_call.zx` 保持 `no_mut` 守卫（零改变 `placement` 临时区域语义），使 `entry/inlined.zx` 精确放行含纯零分配辅助调用（`<= maximum_inline_helper_calls`）的 `mut` 叶子函数，同时 100% 拦截 `MVS-6` `emitPair -> pushField -> pushTag` 等间接分配 `mut` 辅助函数。
    - 为 `thin_wrapper` 补齐 `aggregate && !void_output` 与 `thinCalleeSafe` 被调方安全性守卫（`callee < owner` 非递归、`local && pure && !io && !process && !tasks`），杜绝单标量包装或有副作用/非纯调用绕过 `has_call_alloc`。
2. **收口 `value/input_aliases/origins.zx` 共享 `unwrapScopes`、多层 `Reference` 穿透与仅反向边重扫**：
    - 删除 `origins.zx` 中平行手写的 `peelEmptyScopes` 与 `rowIsAlias` 内联 `ExpressionKind.Scope` 剥壳，统一复用 `@/analysis/ir` 的 `unwrapScopes({ table, start, empty_only: true })`。
    - 在 `resolveTupleElement` 支持多层 `Reference` + 空 `Scope` 链式穿透（至多 16 跳）。
    - 记录未命中行的后向依赖标记 `higher_dep`（`dep > row`）：常规前向拓扑函数（`!has_higher_dep`）单遍（1 pass）直接收敛返回，消除双倍全表扫描；存在反向内联边时按 `any_changed && has_higher_dep && pass < kind_count` 迭代收敛，消除 `pass < 4` 深度截断。
3. **去重 `arena_runtime/declarations/methods/resize/` 重复 `sizeClass` 计算**：
    - 移除 `base_exprs.zx` 中的双份 `sizeClass` 与 `same_small_class`（仅保留 `new_le_small`，行数由 `285L` 降至 `~245L`）。
    - 在 `small_tip_exprs.zx` / `small_tip.zx` / `emit_resize.zx` 的 `if (new_len <= 4096)` 分支内仅绑定一次 `old_cls` 与 `new_cls`，先判 `if (new_cls == old_cls) return true;`，未命中时直接复用同一对 `old_cls`/`new_cls` 计算块尾原地扩容槽位大小，并将指纹由 `v136` 升至 `v137`。

## 2. 共享辅助与严格互斥并发轨道（3 轨 `Gemini Helium (XHigh)`，`Workspace="inherit"`）

- **跨轨共享辅助归属**：
    - `@/analysis/ir` `unwrapScopes`：既有只读共享模块（零修改），由轨 B 直接导入复用。
    - `entry/const.zx` `maximum_body_expressions`：保持名称与值 `320` 不变，`compiler/src/backends/facade/unit_meta/prepare.zx` 无需修改。
    - 三条轨道 `--owns` 文件集合 100% 物理互斥，严禁越界编辑，严禁任何子代理运行 `zig build` 或无路径 `zxc format --write`。

### 轨道清单

- [x] **轨 A（`DX-123` ① 统一语义内联安全性判据、`mut` 零分配调用传播与 `thin_wrapper` 被调方守卫）**
    - `--owns`:
        - `packages/genz/src/analysis/entry/const.zx`
        - `packages/genz/src/analysis/entry/inlined.zx`
        - `packages/genz/src/analysis/uniqueness/order/callee_allocates.zx`
        - `packages/genz/src/analysis/uniqueness/order/placement_call.zx`
        - `packages/test/tests/ownership/mut_lowering_test.zig`
- [x] **轨 B（`DX-123` ② `origins.zx` 复用 `unwrapScopes`、多层 `Reference` 穿透与仅反向边单遍快路径）**
    - `--owns`:
        - `packages/genz/src/analysis/value/input_aliases/origins.zx`
        - `packages/test/tests/midend/cz1_compact_codegen_test.zig`
- [x] **轨 C（`DX-123` ③ `Arena.resize` 单次 `sizeClass` 绑定去重与指纹递增）**
    - `--owns`:
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/resize/base_exprs.zx`
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/resize/small_tip_exprs.zx`
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/resize/small_tip.zx`
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/resize/emit_resize.zx`
        - `packages/compiler/src/backends/zig/fingerprint/const.zx`

## 3. 串行集成与验收步骤（主控执行）

- [x] 主控回收并清理全部 3 个子代理会话（`manage_subagents(Action="kill", ...)`），对改动 `.zx` 运行 `zxc format --check` 与 `zxc lint` 校验。
- [x] 串行构建 `ReleaseFast` `zig build`（固定 `-Dstage0=.../w703-stage3/bin/zxc-bootstrap`），跑通 11 组测试套件（含 `test-cz1`、`test-bt17`、`test-mut`、`test-ownership-contracts`、`test-bounds-proof` 及 `7/7` `test-kit-*`）。
- [x] 空闲隔离运行 37 项 `scripts/run_kit_bench.py` 与单分区 `ReleaseSmall` `smoke_stage1.py`（确认 `emit`、`bin`、`max_rss` 相对 `15w_norm_low` 无爬坡且 `STAGE1_SMOKE=PASS`）。
- [x] 勾选 `docs/todos_self_hosted.md` `[x] DX-123`，更新 `wave-718.md` 与 `HANDOFF.md`，通过 `check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`，清理临时构建缓存并全量提交推送 `origin/master`。
