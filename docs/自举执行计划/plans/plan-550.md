# Plan 550: `DX-13` + `DX-14` 自举前卫生、集中特征表与重叠拷贝安全加固

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-13` 与 `DX-14`（零新公开语法；`system_op.zig` 693L 整文件迁纯 ZX 已归属 `SH2-B` 以严守自举迁移与诊断修复分离）。
> 门禁：`--diagnosis-gate`（纯质量重构、防漏网兜底与重叠安全修复）；验收三阶段自编译不动点 `w550-stage3`。

## 一、核心整改内容

1. **Core 集中特征表与 `align:` 标签格式校验（`DX-14(2)+(3)`）**
    - `packages/core/src/type_table/` 新增纯 ZX `is_unary.zx`、`valid_align_label.zx`（无魔法 ASCII 常数，校验 `idx < field_count`、`align` 为 `1..536_870_912` 的 2 的幂且无坏片段），同步接入 `retained.zx` 与 `root.zig`（`validStructure`）。
    - `packages/core/src/expression_table/` 新增纯 ZX `system_op_traits.zx`（`isAlignedSliceMutation`、`mutatesFirstArg`），供 `genz` `uniqueness` 与 `loop_copy` 统一复用。
2. **清零 `compiler` + `genz` 剩余 12 处 `empty_*.push(` 与 `build_listener_ast.zx:270` 绕写（`DX-13(2)`）**
    - 7 个文件共 12 处 `empty_*.push(` 及 `build_listener_ast.zx:270` 统一改为清晰直观的类型化数组字面量，实现全仓 `empty_*.concat(` 与 `empty_*.push(` 双清零。
3. **收敛 `genz` 类型图 DFS、抽取 `inline_range` AST 辅助与 `parse_field_align.zx` 重写（`DX-13(1)+(3)`、`DX-14(3)`）**
    - `types/reachability/unary.zx` 复用 `core/type_table/is_unary.zx`；`types/has_atomic.zx`、`uniqueness/order/placement_opaque_input.zx`、`expressions/evaluate/copy_shallow_check.zx` 统一复用 `types/reachability/children.zx`。
    - `arena_runtime/declarations/ast/` 新增共享 `inline_range` 结构化 AST 辅助，去重 3 份 `methods/{alloc,free,resize}/inline_fast.zx`（零 `RawCode`/零模板）。
    - `types/definitions/parse_field_align.zx` 改为先早退再分配，消除魔法 ASCII 常数 `61`/`44`/`48`/`57`，遇坏片段保守清零/停止。
4. **抽离 `uniqueness/sites/access_path.zx`、消除易漏网 `_ =>` 兜底与修复 `AlignedSlice.copyFrom` 重叠安全（`DX-14(1)+(2)+(4)`）**
    - 将 `uniqueness/sites/contested.zx` 152 行内嵌辅助抽离至通用 `uniqueness/sites/access_path.zx`（复用 `system_op_traits`，保守处理深层嵌套与下标路径）。
    - `loop_copy/classify_expr.zx` 与 `uniqueness/order/order_expression.zx` 消除依赖前置保护的隐式 `_ => WarningKind.AlignedSliceFill` 与缺省分支。
    - `packages/genz/src/zx/expressions/system_op.zig` `lowerAlignedSliceCopyFrom` 改用基于指针方向的 `std.mem.copyForwards` / `std.mem.copyBackwards` 安全处理重叠切片，并补齐回归测试。

## 二、严格互斥并发轨道与待办清单

### Stage 550-A（2 轨并行）

- [x] **Track 1（`DX-14(2)+(3)` Core 特征表与 `align:` 校验 — OWNS: `packages/core/src/**`）**
    - 新增 `type_table/{is_unary,valid_align_label}.zx` 并接入 `retained.zx`、`root.zig`
    - 新增 `expression_table/system_op_traits.zx`（导出 `isAlignedSliceMutation`、`mutatesFirstArg`）
- [x] **Track 2（`DX-13(2)` Compiler `empty_*.push` 清零 — OWNS: `packages/compiler/src/**`）**
    - 清理 5 个文件共 7 处 `empty_*.push(` 与 `build_listener_ast.zx:270`

### Stage 550-B（3 轨并行，依赖 Stage 550-A 完成）

- [x] **Track 3（`DX-13(1)+(3)` + `DX-14(3)` `genz` `types/` & `arena_runtime/` — OWNS: `packages/genz/src/analysis/types/**`, `packages/genz/src/analysis/arena_runtime/**`）**
    - 重写 `parse_field_align.zx`（先早退、去魔法常数）、`reachability/unary.zx` 接 `core/type_table/is_unary.zx`、`has_atomic.zx` 复用 `reachability/children.zx`
    - 抽取 `arena_runtime/declarations/ast/inline_range.zx` 去重 3 份 `inline_fast.zx`
- [x] **Track 4（`DX-13(1)+(2)` + `DX-14(2)+(4)` `genz` `uniqueness/` + `loop_copy/` + `expressions/` + `store/` — OWNS: `packages/genz/src/analysis/uniqueness/**`, `packages/genz/src/analysis/loop_copy/**`, `packages/genz/src/analysis/expressions/**`, `packages/genz/src/analysis/store/**`）**
    - 抽离 `uniqueness/sites/access_path.zx` 并复用 `system_op_traits`
    - 收敛 `loop_copy/classify_expr.zx`、`uniqueness/{flow/body/writes,function/prepare/operations,order/order_expression}.zx` 消除易漏网 `_ =>`
    - `placement_opaque_input.zx` 与 `copy_shallow_check.zx` 复用 `reachability/children.zx`
    - 清零 `genz` 剩余 5 处 `empty_*.push(`（`is_empty_list.zx`、`effect_adapter_specs.zx`、`read_ref_slot_cases.zx`）
- [x] **Track 5（`DX-14(1)+(4)` 重叠 `copyFrom` 修复与回归测试 — OWNS: `packages/genz/src/zx/expressions/system_op.zig`, `packages/test/tests/ergonomics/m2a_system_memory_test.zig`）**
    - 修复 `lowerAlignedSliceCopyFrom` 重叠切片安全（`copyForwards` / `copyBackwards`）
    - 补齐重叠 `copyFrom`（前向/后向）、`TypeTable` `align:` 畸形标签校验、深层嵌套/下标 `AlignedSlice` 保守所有权拒绝回归测试

### 串行集成与验收（主控执行）

- [x] 完成三阶段自编译不动点（`w550-stage1 == w550-stage2 == w550-stage3`，`ReleaseSmall`，SHA-256 `0af34836305f76830aec3d48178f8f782eda263e527012daa2c5bae335ab9264`，`13.26 MB` / `13,902,448 B`）并刷新 `packages/cli/zig-out/bin/zxc`
- [x] 跑通 `test-m2a`、`test-m2b`、`test-m3`、`test-m4`、`test-fs2b`、`test-fs2c`、`test-ergonomics`、`test-m5-dx11`、`test-ownership-contracts`、`test-loop-string-copy`、`test-generators-cursor`、`test-dx46`、`test-state`、`test-throw`、`packages/compiler zig build test -j2 -Dgenerated-partitions=0`、`doc_examples_drift_test.ts`（`28/28`）
- [x] 独立隔离运行 `smoke_stage1.py --bin .zig-cache/verification-tmp/w550-stage3/bin/zxc-bootstrap --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0`（`wall=11.97s`, `max_rss=428MB`, `bin=13.26MB`, `STAGE1_SMOKE=PASS`）
- [x] 全仓 `format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin .zig-cache/verification-tmp/w550-stage3/bin/zxc-bootstrap` 全绿，勾选 `DX-13` 与 `DX-14` `[x]`，固定 `w550-stage3`，更新文档并全量提交推送
