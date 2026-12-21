# Wave 555 — `BP-1` 67 项内建/扩展属性 `snake_case` 双名兼容与过渡 `stage0` 晋升

> 计划：[plan-555.md](../plans/plan-555.md) · 任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `BP-1` `[x]`（[方案](../../zx_builtin_properties_snake_case_plan.md)）

- **结论**：完成全部 67 项内建/扩展属性 `snake_case` 与旧驼峰的双名兼容接入（覆盖 ZX 15 文件与 RX 推导/条件收窄/`memo_deps_field` 7 文件，零手写 Zig 改动、零体积增幅），补齐 67 项 `snake_case` 执行、RX `<If>` 非空收窄与对象同名字段遮蔽回归测试，并晋升三阶段逐字节不动点过渡 `stage0` `w555-stage3` 解锁全仓 `BP-2`–`BP-5` 迁移。
- **指标**：`w555-stage1 == w555-stage2 == w555-stage3` SHA-256 `980c78ed090ad780601a4e138422e3969e61b40e0b979675d3128b1fea0fbfbc`（`14,266,608 B` / `13.61 MB`，较 `w554-stage3` `+0 B`）；连续 3 次空闲隔离 `smoke_stage1.py` 稳态 `10.97s` (`infer 2781ms / emit 7130ms / write 375ms`, `427MB`)、`10.99s` (`infer 2804ms / emit 7130ms / write 399ms`, `428MB`)、`10.97s` (`infer 2791ms / emit 7114ms / write 402ms`, `428MB`)（均值 `10.98s`）；`test-ergonomics` (`18/18`)、`test-rx-text`、`test-state`、`test-fs2b`/`fs2c`、`test-m2a`/`m2b`、`packages/compiler zig build test` 与 `doc_examples_drift_test` (`28/28`) 全绿；`REPO_RULES=PASS`、`AUDIT=PASS (diagnosis)`、`op_switch=+0`、`ptrCast=+0`、`entries=+0`、`unref_repo=0f/0e`。
- **改动要点**：
    1. **共享规范化函数与 ZX 15 文件切换**：新建 `packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/normalize_name.zx`（67 项旧驼峰 → 规范 `snake_case` 零分配映射）并经 `builtin/index.zx` 导出，在 `resolve.zx`（跳过 `Kind.Object` 用户字段后）、`type_constant.zx`、`traversal/projection.zx`、`hints/project.zx` 接入并统一子处理器为规范 `snake_case` 匹配。
    2. **RX 7 文件双名兼容**：在 `rx/analysis/inference/fields/{builtin,builtin_scalar,builtin_seq,plan}.zx`、`inference/expr/comp/union_field.zx`、`condition/walk.zx` 与 `state_hooks/memo_deps_field.zx` 接入 `normalizeName` 并切换内建匹配为 `snake_case`（严格保护用户声明对象字段不规范化）。
    3. **全覆盖回归测试**：在 `packages/test/tests/ergonomics/builtin_properties_test.zig` 新增 67 项 `snake_case` 编译与运行时校验（含 `std/src/` 限定 `unsafe_utf8_string`、SIMD `Vec` 规约、标量类型常量、`UserObjSnake { is_null: bool }` 遮蔽）及 RX `<If>` `.is_null`/`.is_not_null` 流敏感收窄测试，同时保持全部现有驼峰测试通过。
- **Diff 摘要**：`PROD_ZIG +0/-0 NET=+0`（`FILES_ZIG=0`），`EFF_RX_ZX +93`（`prod_add=+311`，`new_files=1`，`unref_repo=0f/0e`），测试新增 `+525L`。
