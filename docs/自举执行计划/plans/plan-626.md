# Plan 626 — 收口 `[x] CZ-3` / `[x] CZ-4` / `[x] CZ-6`（消除循环 `in` 捕获装箱、嵌套丢弃块、解引用死元组与循环后状态快照复制）

> **前置基准**：`HEAD = 234733b07` · Pinned `stage0` = `w625-stage3` (`17,534,528 B`, SHA-256 `7a1646bf1761ae196ef18249887933ffef637f4d2e852bbc39fe21708f48fc35`)
> **目标**：彻底清零 `CZ-3` 剩余项（`G6` 循环/捕获冗余装箱与出口状态快照复制、`G2` 多层嵌套 `_ = lN: { ... }` 块），收口整个 `CZ-1..6` 专项（余下结构性体积移交 `BS-1b` + `MVS-5`），保持零新语法、零生产 Zig 改动（`PROD_ZIG: +0 -0`），不触发 `emit` / `wall` / `max_rss` 回退。

## 并发轨道（3 条严格互斥 `--owns` Codex 轨道）

- [x] **轨道 1 (`--owns packages/genz/src/analysis/scope/bindings packages/genz/src/analysis/expressions/driver/snapshot`) — 修复 `src == 0`（`in` 参数）在 `callValue` / 非选中 `public_value_output` 循环中的别名借用**：
    - [x] `scope_source.zx`：引入 `no_mut_input = body.mut_mask.is_zero` 守卫全部 `allow_*_input`；当 `!flags.borrow_input && !flags.thread_state && !flags.abi_state && no_mut_input && (!flags.public_value_output || !input_selected)` 时允许 `allow_plain_input`。
    - [x] `alias_candidate.zx`：`src_in_state` 在 `src.is_zero` 时检查 `(allow_borrow_input || allow_plain_input) && state_members` 命中 `0`；收紧 `mode_ok`/`non_borrow_ok` 确保 `safe_borrow` 与 `plain_src_ok` 成立。
- [x] **轨道 2 (`--owns packages/genz/src/printer/simplify`) — 消除多层丢弃块、解引用死捕获元组与循环后只读状态快照复制**：
    - [x] `flatten.zx`：`S.Discard` 支持经由有界嵌套 `E.Block`（最多 4 跳单跳出标签块）追溯至 `E.Unit` / `E.Tuple` 并拍平剥壳。
    - [x] `dead_discard.zx`：`deadTuple` 支持 `E.Dereference(E.Identifier)` 及 `const oN = in.*;` 合成常量元素，消除 `*const in` 别名后残留的死捕获元组。
    - [x] `model.zx` / `scan_statement.zx` / `scan_expr.zx` / `scan_function.zx` / `trivial_binding.zx` / `block_plan.zx`：维护 `O(1)` 前序 `tick`、`last_mutated`（`defer` 域按 `max_u32` 记账）与 `ident_const_ticks`，在零类型注解 `E.Identifier` 别名上仅当 `last_mutated < def_tick` 时放行循环后状态快照折叠（不跨后续写入或 `defer` 写入）。
- [x] **轨道 3 (`--owns packages/test/tests/midend`) — 补齐 `CZ-3` 回归夹具与单元测试**：
    - [x] 新增 `packages/test/tests/midend/fixtures/cz1/cz3_loop_capture_in.zx` 与 `cz3_post_loop_state_copy.zx`（经 `zxc format --write` 排版）。
    - [x] 在 `packages/test/tests/midend/cz1_compact_codegen_test.zig` 新增 2 项编译期结构 + 运行时语义回归（含循环 `in` 捕获各态、`mut` 防护，以及循环后快照折叠与循环内/二次修改前快照保留反例）。

## 串行收口验收（主控执行）

- [x] 清理已完工子代理，构建 `w626-stage1` 并运行 1× `smoke_stage1.py` 初检 `ast_check=PASS`。
- [x] 串行跑通 `packages/test` 定向套件：`test-cz1`（`65/65`）、`test-zc-zero-copy`、`test-ownership-contracts`、`test-mut`、`test-function-updates`、`test-module-generation`、`test-library-link`、`test-midend-opt`、`test-types-sharding`、`test-state`。
- [x] 执行 `w626-stage2` → `w626-stage3` 验证 SHA-256 逐字节一致；空闲 3× `smoke_stage1.py`（`emit 7521/7465/7493ms` avg `7493ms`、`wall 10.67/10.64/10.67s` avg `10.66s`、`max_rss 267/270/270 MB` avg `269.0 MB`）；实测 `alloc_churn_mixed`/`json_parse`/`main p0` 生成体积与循环模式消减计数。
- [x] 完成 `compiler`（`test` `-p4`/`-p0`）/ `pkgs` / `cli`（`test` & `ReleaseSmall`）/ 根 `zig build -Dstage0=...` / `format:check` / `test:rules` / `zxc lint` / `check_repo_rules.py`、缓存清理与 `.cleanup-keep` 更新、切换 `CODEX_DELEGATION=off`、勾选 `[x] RSS-1` 与 `[x] CZ-3`/`CZ-4`/`CZ-6`/`CZ-1..6`、编写 `wave-626.md` 与 `HANDOFF.md`、通过 `audit_wave.py --base HEAD --wave-gate --check-serve` 后英文 `feat(genz): ...` 提交推送。
