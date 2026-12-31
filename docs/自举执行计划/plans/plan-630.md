# Plan 630 — `MVS-6a2`: Compiler & Lint Fixes Surfaced by `MVS-6b` Dogfooding

> 严格遵守 `AR-31`（本波仅修复编译器与 Lint 缺陷，`PROD_ZIG: +0 -0`，不夹带基准重写）；全部子代理均 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`、`--owns` 严格互斥、严禁子代理跑 `zig build`。基准补丁已暂存 `.zig-cache/verification-tmp/mvs6b_bench.patch` 与 `build_ast_node.zx`，留待 `Plan 631` 恢复验收。

## 并发执行轨道（严格互斥 `--owns`）

- [x] **轨道 A (`--owns packages/lint/src/syntax/style/shortcut/null_check.zx,packages/test/tests/ergonomics/shortcut_lint_test.zig`) — 豁免 `mut` 字典槽位 `??` 绑定**：
    - [x] 在 `null_check.zx` 检查 `Operator.Coalesce` 时，若当前节点为 `StatementKind.MutBind` 顶层 RHS（`stmt.first == in.row`），直接放行返回 `null`；普通 `const` 的 `?? 0`/`?? []`/`?? ""`/`?? false`/`?? true` 与 `mut` 内部子表达式继续拦截。
    - [x] 在 `shortcut_lint_test.zig` 补齐正反例单测并运行 `zxc format --write`、`zxc lint`、`zig ast-check` 与 `git diff --check`。

- [x] **轨道 B (`--owns packages/genz/src/analysis/uniqueness/owned/{drop_mut_safe,drop_value_step,ir_index,drop_safe,drop_origin_helpers,drop_value_expr}.zx,packages/test/tests/ownership/bt17_memory_model_test.zig`) — 修复 `drop_mut_safe`、`ir_index`、`copy(storageFree[])` 与循环捕获 `TupleField` `HeapEmpty` 识别**：
    - [x] 修复 `drop_mut_safe.zx`：将 `live: bool[]` 传入 `findUniqueScopeBinding` 并过滤非活跃 `Scope` 行（`s.row < live.length && live[s.row]`），同时恢复 `decodeOptional(table.extra[first + 1 + b.j])` 与 `sym.is_null => b.count = 2`（`fail-closed` 拦截匿名绑定 `none_id`）。
    - [x] 修复 `ir_index.zx` 与 `drop_safe.zx`：为 `IndexQuery.BuildLinks` 增加可选 `live?: bool[]` 参数，`buildLinks` 跳过非活跃节点行，由 `drop_safe.zx` 传入 `live`，防止内联展平残留的死 `Scope` 截断父指针链。
    - [x] 修复循环多变量只读环境捕获导致的 `HeapEmpty` 识别断链：`drop_origin_helpers.zx` 支持沿 `Scope`/`Reference` 解析 `TupleField` 到捕获 `Tuple` 槽位，`drop_value_expr.zx` 对 `HeapEmpty` 放行，`drop_value_step.zx` 对 `HeapEmpty` `Scope` 绑定提前放行。
    - [x] 更新 `drop_value_step.zx`：`UnaryOperator.Copy` 结果若为元素 `storageFree` 的 `Kind.List`，直接返回 `{ ok: true, work, iter_work }`，令 `copy(in.backing.slice(...))` 在驱逐覆写时保留确定性 `zx.drop(`。
    - [x] 在 `bt17_memory_model_test.zig` 新增 2 项 E2E 单测：（1）`copy(slice)` 负载 + 标量 `MutProject` 共存保留 `zx.drop(` 且零泄漏；（2）反例：经 `MutProject` 别名非标量堆字段时禁发 `zx.drop(` 且 `SCRUB+GUARD` 零双释放。
    - [x] 运行 `zxc format --write`、`zxc lint`、`zig ast-check` 与 `git diff --check`。

- [x] **轨道 C (`--owns packages/genz/src/analysis/map_runtime/declarations/mutate/get_or_put_grow.zx`) — 对齐 `getOrPutDefaultSlow` 扩容节奏**：
    - [x] 将 `@max(8, self.cap * 2)` + `capacityFor(new_cap)` 改为 `new_len = self.len + 1`、`new_bcount = capacityFor(new_len)`、`new_cap = maxLoad(new_bcount)`、`growth_left = new_cap - self.len`，与 `setSlow` 保持同节奏（消除 100k 键下的 15 次反复 rehash 与 262,144 桶过冲）。
    - [x] 运行 `zxc format --write`、`zxc lint` 与 `git diff --check`。

## 串行收口验收（主控执行）

- [x] 3 轨完成后立即 `kill` 清理全部子代理；串行编译 `w630-stage1` 并重编 `./zig-out/bin/zxc` 与 `packages/cli`；先跑短 `smoke_stage1.py` 探活。
- [x] 跑通 `test-shortcut-lint`、`test-bt17`（常规 + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`）、`test-mut`、`test-map-set`、`test-ownership-contracts`、`test-zc-zero-copy`、`test-function-updates`、`test-m2a`、`test-rt-debug`、`test-state`、`test-cz1`。
- [x] 构建 `w630-stage2 == w630-stage3` 逐字节不动点、重编 `compiler -p4/-p0` / `lint` / `pkgs` / `cli` / 根 `zig build`、跑 3× 空载 `smoke_stage1.py`。
- [x] 跑 `format:check`、`test_repo_rules.py`、作用域 `zxc lint`、`check_repo_rules.py`、更新 `.cleanup-keep`（保留 `w630-stage3`、`mvs6b_bench.patch` 与 `build_ast_node.zx`）、运行 `clean_build_artifacts.py --min-age-hours 2 --apply`、更新 `plan-630.md`/`wave-630.md`/`HANDOFF.md`、过 `audit_wave.py --diagnosis-gate` 后全量提交推送并 `enter_plan_mode` 推进 `Plan 631`。
