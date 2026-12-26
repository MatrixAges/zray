# Plan 624 — `CZ-3` / `CZ-4` 极简代码生成收口批

> **前置基准**：`HEAD = 2a1206959` · Pinned `stage0` = `w623-stage3` (`17,847,088 B`, SHA-256 `6126d2740ec6bdf6fe7567fd85f6ac4ca21fc76dcc105371c6ea3fa9f609e67a`)
> **约束**：纯 `.zx` / `.rx` / 测试改动，`PROD_ZIG: +0 -0`，所有 `.zx`/`.rx` 严格遵守 `snake_case` 内建属性与 `SKILL.md`。

## 目标与分工（4 条严格互斥 `--owns` 并发轨道）

- [x] **轨道 1 (`--owns packages/genz/src/printer`)**：
    - [x] `packages/genz/src/printer/simplify/flatten.zx`：对 1 语句跳板 `E.Block` 放开 `unwrapExpr`，拍平循环内单跳板包裹与 `_ = lN: { ...; break :lN {}; };`（`cz3_flatten_loop_discard` 通过）。
    - [x] `packages/genz/src/printer/simplify/block_plan.zx`：放开仅服务下标/字段 `S.Assignment` 消费的平凡临时别名内联（`can_alias = alias_origin`），消除 `const oN = vM; a.ptr[i] = oN;` 击鼓传花绑定。
    - [x] `packages/genz/src/printer/simplify/omit_binding_type.zx`：支持在具体右值上省略 `: zx_abi.zx.Vec(N, T)` / `: zx.Vec(N, T)` 冗余绑定注解（`main` `typed vec consts` `425 -> 10`）。
- [x] **轨道 2 (`--owns packages/genz/src/analysis/state/list packages/genz/src/analysis/expressions/aggregate/execute packages/genz/src/analysis/external`)**：
    - [x] 新建 `packages/genz/src/analysis/state/list/emit/emit_empty.zx` 并接入 `sequence_next.rx` / `sequence_list.rx`：空 `State` 列表 `[]` 直接发射 `val_XXXX{ }`（利用 `zx.Slice(T)` 默认字段），消除 `main` `5,023` 处 `fromSlice(@as([]const T, comptime &[_]T{}), 0)`（`5,023 -> 0`）。
    - [x] `packages/genz/src/analysis/external/finish.zx`：在 `!in.uses_allocator` 时把 `_ = allocator;` 提前至 `const native_result = ...;` 之前，使 `block_plan.zx` 自动折叠 `const native_result` 直接 `return ...;`（`main` `const native_result` `121 -> 0`）。
- [x] **轨道 3 (`--owns packages/genz/src/analysis/types/definitions packages/genz/src/analysis/native_namespaces`)**：
    - [x] `packages/genz/src/analysis/types/definitions/{collect_root_types.zx,build.rx,native_origin.zx}` 与 `packages/genz/src/analysis/native_namespaces/{model.zx,emit/build.rx,types.zx,finish.zx}`：当存在精准 `reachable_functions` / `reachable_types` 时，停止无条件把全部未调用原生模块类型（`Vec16x3`/`Vec8x3`/`Vec16x4`/`Vec24`）标为根或写入 `abi.native` / `abi.layouts`（`alloc_churn_mixed` `typ_` `18 -> 14`，`abi.zig` `26,669 -> 25,953 B`）。
- [x] **轨道 4 (`--owns packages/test/tests/midend`)**：
    - [x] 在 `packages/test/tests/midend/fixtures/cz1/` 新增 `cz3_flatten_loop_discard.zx`、`cz3_empty_state_list.zx`、`cz3_vec_binding_elide.zx`。
    - [x] 在 `packages/test/tests/midend/cz1_compact_codegen_test.zig` 补充上述 5 项极简生成与原生类型摇树回归测试（`test-cz1` 63/63 全绿）。

## 串行收口验收（主控执行）

- [x] `w624-stage1` 构建 + `packages/test` 目标套件（`-j4 -Dgenerated-partitions=4`：`test-cz1` 63/63、`test-module-generation`、`test-library-link`、`test-types-sharding`、`test-zc-zero-copy`、`test-ownership-contracts`、`test-midend-opt`、`test-bt16`、`test-pipeline`、`test-bt17`、`test-map-set`、`test-state`、`test-simd-semantics`、`test-m2b`、`test-m5-dx11`、`test-standard-path` 全绿）+ `packages/compiler`（`test` & `Debug -p0`）/ `packages/pkgs` / `packages/cli`（`test` & `ReleaseSmall`）/ 根 `zig build`。
- [x] `w624-stage2 == w624-stage3` 三阶段不动点一致（`17,551,008 B` / `16.74 MiB`，`-296,080 B`）+ 3× 空载 `smoke_stage1.py`（`11.00s avg / 269.3 MB avg`，`ast_check=PASS`）+ `main`（`p0` `23.17 MB`，`p4` `-405.9 KB`）/ `alloc_churn_mixed`（`abi.zig` `25,953 B`）实测对比。
- [x] 清理过期缓存、更新 `todos_self_hosted.md` / `wave-624.md` / `HANDOFF.md`、全仓规则与审计全绿并提交推送。
