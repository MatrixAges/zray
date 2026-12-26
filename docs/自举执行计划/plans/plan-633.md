# Plan 633 — 修复 `mut` 代码生成三项通用编译器缺陷（`AR-31` 前置修复，试点工作暂存至 Scratch）

> 严格遵守 `AR-31` 与零生产 `.zig` 修改（`PROD_ZIG: +0 -0`）；已将 `ast/emit`、`runtime_ast/mut` 与 3 个运行时子系统试点改造保存至对话 `scratch/`（`plan634_pilot.patch` + `plan634_pilot_new.tar.gz`），本轮先修复并晋升 `w633-stage3` 引导器，再于 Plan 634 恢复落地试点。全部子代理均 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`、`--owns` 严格互斥、严禁子代理跑 `zig build`、完成后立即清理。

## 阶段 0：暂存试点与清理工作区

- [x] 将已完成通过前置语义检查的 `ast/emit`、`runtime_ast/mut` 与 3 子系统试点导出至会话 `scratch/`（`plan634_pilot.patch`、`plan634_pilot_new.tar.gz`），工作区重置至干净 `HEAD` 并更新本计划文档。

## 阶段 1：并发修复与回归测试（2 路互斥 `--owns`）

- [x] **轨道 A (`--owns packages/genz/src/analysis/entry/inlined.zx, packages/genz/src/analysis/state/element_storage.zx, packages/genz/src/analysis/state/grown_table.zx, packages/genz/src/analysis/state/duplicates.zx, packages/genz/src/analysis/tasks/parallel/execute/mutation/dispatch.zx`)**：
    - [x] `entry/inlined.zx`：排除 `MutRef`/`MutWrite`/`MutProject`，避免纯嵌套切片 `mut` 辅助函数被连环 `pub inline` 撑爆 Zig 编译期分支预算。
    - [x] `state/element_storage.zx`：`mutable_child` 补充 `internal_hidden` 守卫，防止函数内部 `mut` 修改含 `u8[][]` 结构体污染外部只读 `string[]`/`u8[][]` 字段，导致无 `OutOfMemory` 误差集的只读函数被动插入 `allocator.alloc`。
    - [x] `state/grown_table.zx` + `state/duplicates.zx`：为 `scanTable` 补充 `mut_only?: bool`，在 `duplicates.zx` 计算 `mut_owned: bool[]` 确保被 `mut` 直接写入的宽结构体（>7 字段）不被误装箱为 `typ_*`。
    - [x] `tasks/parallel/execute/mutation/dispatch.zx`：为 `MutWrite` 右值按目标字段/索引所属容器的 `selected`/`state_elements` 计算精确 `layout`，消除 `[]const T = zx.Slice(T)` 类型失配。
    - [x] 通过 `./zig-out/bin/zxc format --write`、`./zig-out/bin/zxc lint` 与 `git diff --check`。
- [x] **轨道 B (`--owns packages/test/tests/ownership/mut_lowering_test.zig`)**：
    - [x] 在 `mut_lowering_test.zig` 新增 3 项端到端回归测试：（1）多切片 `mut` 链式辅助函数不发射 `pub inline fn`；（2）修改含 `string[]` 字段的局部结构体不向只读 `string[]` 辅助函数注入 `OutOfMemory`；（3）`>7` 字段宽 `mut` 结构体同时进列表字面量与双返回字段编译及运行全绿。
    - [x] 通过 `zig fmt`、`zig ast-check` 与 `git diff --check`。
- [x] **阶段 1 串行验收**：`kill` 清理全部子代理（`manage_subagents(Action="list")` 归零），核对 `git diff --stat` 与 `PROD_ZIG: +0 -0`。

## 阶段 2：三阶段自举晋升与全量测试验收

- [x] 清 `bootstrap-functions` 缓存完成三阶段自举（`w633-stage1` -> `w633-stage2` -> `w633-stage3`），验证 `stage2 == stage3` 字节/SHA-256 完全一致，并使用 `w633-stage3` 重建 `packages/compiler`、`packages/pkgs`、`packages/cli` 与根 `zig build`。
- [x] 在 `packages/test`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）跑通 `test-mut`、`test-bt17`（常规 + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`）、`test-m2a`、`test-m2b`、`test-fs2b` 之外其余全部 10 项测试套件（`116/116 steps succeeded; 482/482 tests passed` + `SCRUB+GUARD BT17 PASS`，`test-fs2b` 有 1 项与本轮无关的既有块空行格式负面测试用例报错已单列说明）。
- [x] 使用 `w633-stage3` 跑 3 次空载 `scripts/smoke_stage1.py`（`10.74s / 268MB`、`10.71s / 267MB`、`10.75s / 269MB`，全部 `ast_check=PASS`）。
- [x] 运行 `zxc format --check`、`zxc lint`、`zig fmt --check`、`test_repo_rules.py`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`），检查 `AGENTS.md` 健康日期，更新 `.cleanup-keep`、`plan-633.md`、`wave-633.md`、`HANDOFF.md`，全量提交并推送，随即进入 Plan 634 恢复落地试点。
