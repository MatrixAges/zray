# Plan 635 (`AR-31`) — 修复 `mut` 临时区逃逸/回收安全性 + 清零 `DX-65`/`DX-66` 并晋升 `w635-stage3`

> 严格遵守 `AR-31`（编译器安全修复、规则清零与三子系统试点分离提交）与零生产 `.zig` 修改（`PROD_ZIG: +0 -0`）；保留 `scratch/` 中 `plan634_pilot.{patch,tar.gz}` 完好待晋升 `w635-stage3` 后于 Plan 636 立即落地。全部子代理均 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`、`--owns` 严格互斥、严禁跑 `zig build`、完成即清理。

## 阶段 0：复位试点并更新计划

- [x] 将工作区复位至干净 `HEAD`（`e0d1125eb`），确认 `scratch/plan634_pilot.{patch,tar.gz}` 完好保留。

## 阶段 1：3 路并发修复与回归测试（严格互斥 `--owns`）

- [x] **轨道 A (`--owns packages/genz/src/analysis/uniqueness/order/placement_model.zx, packages/genz/src/analysis/uniqueness/order/placement_observes.zx, packages/genz/src/analysis/uniqueness/order/placement_candidate.zx, packages/genz/src/analysis/uniqueness/order/callee_drop_safe.zx, packages/genz/src/analysis/functions/body/execute/driver/build_body_input.zx`)**：
    - [x] 在 `placement_model.zx`（`FunctionReads`）与 `build_body_input.zx` 接入 `mut_masks`。
    - [x] `placement_observes.zx` 对带 `mut` 参数的 `Call` 一律返回 `Use.Escape`，阻断把局部列表参数误放进 `defer zx_scratch_arena.deinit()` 导致悬空指针（修复 `@import(void)`）。
    - [x] `placement_candidate.zx` 禁止带 `mut` 参数的非 `void` `Call` 直接使用调用方 `zx_scratch_allocator` 扩容器。
    - [x] `callee_drop_safe.zx` 对带 `mut` 参数的调用标记非 `drop-safe`。
    - [x] 通过 `./zig-out/bin/zxc format --write`、`./zig-out/bin/zxc lint` 与 `git diff --check`。
- [x] **轨道 B (`--owns packages/genz/src/analysis/capability/growth/body.zx, packages/genz/src/analysis/tasks/parallel/execute/mutation/place.zx, packages/compiler/src/zx/analysis/mut_check/expr/check_return_escape.zx, packages/genz/src/analysis/uniqueness/order/place_step.zx, packages/genz/src/analysis/uniqueness/order/mut_place.zx, packages/genz/src/analysis/uniqueness/order/index.zx, packages/genz/src/analysis/state/element_storage.zx, packages/genz/src/analysis/state/grown_table.zx`)**：
    - [x] `DX-65`（1/2）：`capability/growth/body.zx` 补齐 `ExpressionKind.MutProject` 增长判定；`mutation/place.zx` 与 `mut_check/expr/check_return_escape.zx` 补齐 `MutProject` 显式路径守卫。
    - [x] `DX-66`（2）：新增零分配单步辅助模块 `uniqueness/order/place_step.zx` 并由 `index.zx` 导出，统一收敛 `mut_place.zx`、`element_storage.zx` 与 `grown_table.zx` 的 3 处重复 `mut` 路径链遍历。
    - [x] 通过 `./zig-out/bin/zxc format --write`、`./zig-out/bin/zxc lint` 与 `git diff --check`。
- [x] **轨道 C (`--owns packages/test/tests/ownership/mut_lowering_test.zig, packages/test/tests/ergonomics/fs2b_system_memory_test.zig, artifacts/metrics/perf-analysis/scripts/parse_docs.ts`)**：
    - [x] `mut_lowering_test.zig` 新增 3 项端到端测试：（1）`mut` 辅助函数传递局部 `[id]` 切片不进 `zx_scratch_allocator` 不悬空；（2）仅含 `MutProject` 写入 `Map` 的入口增长判断与运行正确；（3）`DX-66` 公有端口 `u8[][]` 经 `mut` 拷贝索引保持外部 ABI 且不向只读读者注入 `OutOfMemory`。
    - [x] `DX-66`（1）：补齐 `fs2b_system_memory_test.zig` 中 `neg_store_acquire`/`neg_store_acqrel` 空行，并在 `expectCompileError` 拒绝 `.spacing` 遮蔽，恢复全部 9 条 `MemoryOrder` 语义负测。
    - [x] `DX-65`（3）：扩展 `parse_docs.ts` 解析近期单文件英文 `wave-*.md` 指标并运行 `node --experimental-strip-types` 实测验证。
    - [x] 通过 `zig fmt`、`zig ast-check` 与 `git diff --check`。
- [x] **阶段 1 串行清理**：`kill` 清理全部 3 个子代理（`manage_subagents(Action="list")` 归零），`--report-unreferenced --workspace` 确认归零，`PROD_ZIG: +0 -0`。

## 阶段 2：先 `stage1` 验证再三阶段晋升 `w635-stage3` 与收口

- [x] 清缓存使用 `w634-stage3` 编译 `w635-stage1`，先运行 `test-mut`（`28/28`）与 `test-fs2b` 全绿。
- [x] 完成 `w635-stage2 -> w635-stage3` 三阶段字节/SHA-256 严格一致，清缓存重建全工作区（`packages/{compiler,pkgs,cli}` 与根 `./zig-out/bin/zxc`），跑通全部 11 项测试套件（含 `test-fs2b` 与 `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` `test-bt17`）及 3 次空载 `smoke_stage1.py`。
- [x] 在 `docs/todos_self_hosted.md` 勾选 `[x] DX-65` 与 `[x] DX-66`，通过 `zxc format --check`、`zxc lint`、`zig fmt --check`、`parse_docs.ts` 冒烟、`test_repo_rules.py`、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin`，更新 `.cleanup-keep`、`plan-635.md`、`wave-635.md`、`HANDOFF.md` 并清理旧目录（保留 scratch 试点包），全量提交推送后转入 Plan 636。
