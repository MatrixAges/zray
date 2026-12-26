# Plan 636 — `MVS-6c` / `AR-22` 在 `w635-stage3` 上落地三子系统 `mut` AST 发射试点

> 在已含五项 `mut` 编译器修复（含 `placement_observes` `mut` 调用逃逸封堵与 `element_storage` `markIndexedMut` 收窄）的 `w635-stage3` 上恢复并落地 `packages/genz/src/ast/emit/`、`packages/genz/src/analysis/runtime_ast/mut/` 与三项运行时迁移（`page_region_runtime`、`parallel_map_runtime`、`vector_runtime` + `types/definitions/vector.rx`）；严守 `PROD_ZIG: +0 -0`、`unref == 0`、`ZXC_RESIDENT_GENERATOR=0`、禁跳过 `test-fs2b`、禁分枝/worktree。

- [x] 从 `scratch/` 恢复 `ast/emit/`、`runtime_ast/mut/` 与三项迁移改动（仅解压 `packages/` 防止覆盖 `plan-633.md`），确认零 `.zig` 修改、`zxc format --check`、`zxc lint` 及 `--report-unreferenced --workspace` 归零。
- [x] 使用 `w635-stage3` 构建 `w636-stage1`，记录产物二进制体积与生成 Zig 字节数变化，并先在 `w636-stage1` 上运行 `test-mut`、`test-fs2b`、`test-simd-semantics`、`test-m2a`、`test-m2b` 确认全绿。
- [x] 完成 `w636-stage2 -> w636-stage3` 三阶段字节/SHA-256 严格一致，清缓存重建工作区（`packages/{compiler,pkgs,cli}` 与根 `./zig-out/bin/zxc`），跑通全部 11 项测试套件（含 `test-fs2b` 与 `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` `test-bt17`）与 3 次空载 `smoke_stage1.py`。
- [x] 通过 `test_repo_rules.py`、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin`，更新 `.cleanup-keep`、`plan-636.md`、`wave-636.md`、`HANDOFF.md`，清理旧目录与 scratch 试点包，全量提交并推送后进入 Plan 637。
