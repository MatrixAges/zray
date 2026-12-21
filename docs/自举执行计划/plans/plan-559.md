# Plan 559: `DX-17` + `DX-18` 诊断精准化、溢出防退化与 `Array.concat` 零分配快路径

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-17`、`DX-18`（响应 [行为健康诊断](../../behavior_health_diagnosis.md) 纠偏指令 #4）
> 前置：`Wave 558` (`b53488e34`) 已提交推送，当前固定 `stage0`：`.zig-cache/verification-tmp/w558-stage3/bin/zxc-bootstrap`（SHA-256 `e8cfe906...`，`13.80 MB`，`smoke_stage1.py` 均值 `11.08s`）
> 门禁：`--diagnosis-gate`（纯诊断/防退化/性能收口里程碑，不迁 Zig 业务逻辑；必过 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin ...`、`REPO_RULES=PASS`、三阶段逐字节不动点 `w559-stage1 == w559-stage2 == w559-stage3`、空闲隔离连续 3 次 `smoke_stage1.py` 稳态 `<= 11.4s` / `<= 1200 MB`、`packages/cli` `ReleaseSafe` + 单元测试 + Tier 1 与专项回归全绿）。
> 策略：严格按 3 条互斥 `--owns` 并发轨由 `Gemini Helium (High)` 子代理并行实现，主控串行集成与验收（严禁子代理运行 `zig build`）。

---

## 一、并行实施轨道（严格互斥 `--owns`，`Model="Gemini Helium (High)"`，`Workspace="inherit"`）

- [x] **Track A（`DX-17` `ReleaseSafe` 回归补齐、`@min` `: usize` 标注与 `O(n²)` 去重清零）**
    - **OWNS**: `packages/compiler/build/generate_parser.zig`, `packages/compiler/src/backends/zig/library.zig`, `packages/compiler/src/backends/zig/modules.zig`, `packages/compiler/src/rx/analysis/state_hooks/extract_memo_deps.zx`, `packages/compiler/src/zx/analysis/analyzer/module/effects/input_effects.zx`, `scripts/verify_tier1.py`, `scripts/test_repo_rules.py`
    - 显式标注 4 处 `@min(..., 12/16)` 的 `worker_count: usize`（`generate_parser.zig:271`、`library.zig:246`、`modules.zig:469,933`）；
    - 在 `scripts/verify_tier1.py` 增加 `ReleaseSafe` `zxc check` 回归步骤，检测导入 `std:*`（`functions.roots.len > 16`）的真实仓内样例，确保 `ReleaseSafe` 溢出陷阱不再漏网；
    - `extract_memo_deps.zx` 将 `st.seen` 从 `string[]` + `.includes(...)` 改为 `Set<string>`；
    - `input_effects.zx` 将 `seen: u32[]` + `seen.includes(id) || seen.length >= 4096` 改为 `Array.filled(total, false)` 位图去重并移除硬编码 `4096` 截断与冗余步数截断。

- [x] **Track B（`DX-18(2)` `ownership-conflict` 真实字段路径与跨调用被调文件定位）**
    - **OWNS**: `packages/genz/src/analysis/loop_copy/**`, `packages/genz/src/zx/render.zig`, `packages/test/tests/ownership/returns_test.zig`
    - 升级 `resolve_name.zx`：解包 `Kind.Optional`、支持 `Kind.TaggedUnion` 变体名（`types.field_names[first + f_idx]`）并沿 `OptionalValue`/`Some`/`TupleField` 回溯，消除合法投影上的 `"field"` 掩盖；
    - 升级 `resolve_slot_expr.zx` 返回 `{ expr_id, slot }` 并新增 `resolve_slot_path.zx` 沿 `slot_layout` + `types` 将 `offender` 内部剩余子槽偏移展开为精确嵌套字段链（如 `$in.LowerTypeOnlyEntry.precomputed_types.bundle.expressions`）；
    - 在 `loop_copy/model.zx`（`AnalyzeInput` 新增可选 `function_files?: string[]`）与 `packages/genz/src/zx/render.zig`（透传 `program.functions.files`）打通跨调用被调文件追踪，在 `inspect_call.zx` 定位导致写入的被调文件并在 `format.zx` 输出 `(mutated inside '<file>')`（不改变 `Warning` C/Zig ABI）；
    - 在 `packages/test/tests/ownership/returns_test.zig` 补齐 `TaggedUnion` + 嵌套可选结构体跨调用 `ownership-conflict` 诊断回归测试（验证包含真实变体/字段名与被调归属且不再出现 `'$in.field'`）。

- [x] **Track C（`DX-18(1)` `Array.concat` 空切片零分配快路径与回归测试）**
    - **OWNS**: `packages/genz/src/analysis/growth/declarations/allocate.zx`, `packages/genz/src/analysis/growth/declarations/reserve_exclusive_raw.zx`, `packages/genz/src/analysis/collections/append/**`, `packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig`
    - 在 `allocate.zx` 为 `required == 0` 增加直接返回 `&.{}` 的零分配快路径（跳过 `allocator.alloc(T, 0)` 与 `mem.copy`）；
    - 在 `collections/append/` 与 `reserve_exclusive_raw.zx` 为 `Array.concat` 空右操作数（`added == 0`，且源切片无需扩容拷贝时）提供零分配快路径，保证空列合并无多余堆分配与 `memcpy`；
    - 在 `packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig` 补齐 `Array.concat` 空切片（空+空、非空+空）行为与零分配回归测试。

---

## 二、主控串行集成、全量验收与提交推送

- [x] **主控串行验收与提交**：子代理全部完成并立即清理后，主控跑 `zxc lint`、`zig fmt`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`，构建三阶段不动点（`w559-stage1 == w559-stage2 == w559-stage3`），重建 `packages/cli`（`ReleaseSafe`），跑空闲隔离连续 3 次 `smoke_stage1.py`（稳态 `<= 11.4s` / `<= 1200 MB`），跑通 `verify_tier1.py` 新增 `ReleaseSafe` `zxc check`、`dx46`、`ownership/returns_test`、`compiler`/`cli` 单测、`packages/test` 核心套件、`check_repo_rules.py` 与 `unref_repo == 0f/0e`，勾选 `docs/todos_self_hosted.md` 中 `DX-17` 与 `DX-18` 为 `[x]`，记录 `wave-559.md` 与 `HANDOFF.md`，提交 `feat(...)` 并推送。
