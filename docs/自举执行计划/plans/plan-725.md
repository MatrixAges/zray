# Plan 725 — `GS-4` (`[x] GS-1..4`) + `DX-133` + `DX-131` + `DX-125`

## 目标与范围

合并不涉及删 Zig 迁移的四项正交工具链/语义/代码生成收口任务（走 `--diagnosis-gate`，严格保证零无关 Zig 删减混编、零新增越界、零 `worktree`）：

1. **`GS-4` + `DX-133`（同步收口 `[x] GS-1..4`）**：在 `packages/lint/src/semantic/tuple_input/` 新增零误报语义写法提示 `hint[tuple-input-unpack]`（仅针对包内非公开导出、无任何外部 `.zx`/`.rx` 类型或契约引用、无同文件额外引用、无 `Context`/泛型/C 导出、参数 `1..3` 个的 `export type Input = [A, ...]` + 函数体首行 `const [a, ...] = in` 且后续不再引用 `in` 的内部模块提示可直接写具名参数函数，保持退出码 `0`）；按 `15:04` 巡检 `DX-133` 要求一步到位采用“单文件无状态提取 `FileSummary` + 单遍独占 `Set<string>` 汇总”消除跨文件 `O(N²)` `copy(...).concat(...)`，物理移除自造 `normalize_path.zx` 与重复 `isAbsPath`/`parentDir`/`basename` 统一复用 `std:path`、`@/source` `expandParentN`、`@/comments` `codeScan` 与 `@/rx/bounds` `commentEnd`，接入 `zxc lint --semantic` 并在 `options_test.ts` 补齐正反例单测。
2. **`DX-131`**：在 `packages/compiler/src/zx/analysis/semantic/types/validation/hashable_key.zx` 放行 `Kind.Optional`（递归校验载荷类型，复用 `visited` 防环；`f64?`、`u64[]?` 等不可哈希载荷仍报错），将 `packages/compiler/src/backends/zig/output/type_shards/render/dedup_imports.zx` 从 `{ path, has_via, via }` 手工标记位简化回 `Interner<{ path: string, via?: u8[] }>`，并在 `s4b1_map_set_test.zig` 补齐顶层 `T?`（含 `u32?`/`string?`/`u8[]?` 长短串与 `null`）及嵌套可选字段结构体的正反例单测。
3. **`DX-125`**：根治 `packages/genz` 在 `match <subject>` 分支含 `mut`/可失败调用（触发 `mutation/dispatch.zx` 清空 `lower.cache`）时丢失预求值主体引用 `subject_ref` 导致重算主体并留下未引用 `const oN = <cond>;`（Zig 报 `unused local constant`）的缺陷，在 `MatchCursor` 与 `analysis/match/` 显式透传 `subject_reference` 供 `Operation.Equality` 左操作数与 `Operation.Subject` 直接消费，递增 `fingerprint/const.zx`（`v141 -> v142`）并在 `mut_lowering_test.zig` 补齐编译+运行回归单测。

## 共享辅助函数与互斥 `--owns` 并发轨道（3 轨并行，`Model="Gemini Helium (XHigh)"`，`Workspace="inherit"`）

无跨轨共享新建辅助函数；三轨文件与目录边界严格互斥：

- [x] **轨 A（`GS-4`）** — `--owns`: `packages/lint/src/`, `packages/cli/src/cli/lint/`, `packages/test/tests/semantic_lint/options_test.ts`
    - 新增 `packages/lint/src/semantic/tuple_input/`，经 `packages/lint/src/facade/{cli_model.zx,cli.rx}` 暴露 `Op.LintTupleInput`；
    - 在 `packages/lint/src/source.zig` 与 `packages/cli/src/cli/lint/semantic.zig` 薄接入 `collectTupleInputHints`（逐文件 `step_arena.reset`，不触碰既有无关 Zig 函数）；
    - 在 `packages/test/tests/semantic_lint/options_test.ts` 补齐内部 `1..3` 元组首行拆包正例及外部 `import type { Input }`、RX `<Type>`/`<Call>`、`pkg.yaml` `exports`、`>= 4` 元组/对象 `Input`、函数体二次引用 `in`/私有函数引用 `Input` 等反例。
- [x] **轨 B（`DX-131`）** — `--owns`: `packages/compiler/src/zx/analysis/semantic/types/validation/hashable_key.zx`, `packages/compiler/src/backends/zig/output/type_shards/render/dedup_imports.zx`, `packages/test/tests/collections/s4b1_map_set_test.zig`
    - `hashable_key.zx` 增加 `Kind.Optional` 压栈递归校验；
    - `s4b1_map_set_test.zig` 新增顶层 `u32?`/`string?`/`u8[]?` 与结构体嵌套 `via?: u8[]` 键值区分及 `f64?`/`u64[]?` 报错回归测试，并在 `w725-stage1` 引导后将 `dedup_imports.zx` 简化为 `Interner<{ path: string, via?: u8[] }>` 经 `w725-stage2 == w725-stage3` 自举验证。
- [x] **轨 C（`DX-125`）** — `--owns`: `packages/genz/src/analysis/match/`, `packages/genz/src/analysis/tasks/parallel/execute/`, `packages/compiler/src/backends/zig/fingerprint/const.zx`, `packages/test/tests/ownership/mut_lowering_test.zig`
    - `analysis/match/` 新增 `Operation.Subject` 与可选 `subject_reference?: u32` / `pre_resolved_left?: u32`，`tasks/parallel/execute/{model.zx,match_run.rx,match_dispatch.zx}` 持久化并直传 `$ctx.subject.reference`；
    - `packages/compiler/src/backends/zig/fingerprint/const.zx` 升级 `zxc.zig.input.v141 -> zxc.zig.input.v142`；
    - `mut_lowering_test.zig` 新增 `const x = match <bool_expr>` 与多分支 `match <expr>` 携带 `mut` 调用（循环内与函数顶层）的编译运行与单次求值回归单测。

## 串行验证与收口清单（仅主控执行）

- [x] 根 `zig build`、`packages/compiler` `zig build test`、`packages/cli` `zig build test -j2`
- [x] `packages/test` 目标单测：`test-map-set`、`test-mut`、`test-cz1`、`test-module-generation`、11 套 `semantic_lint`（含 `options_test.ts` `15/15` 与 `pitfalls`）
- [x] `packages/compiler` 三阶段冷自编译（`w725-stage2 == w725-stage3` 逐字节一致）+ 空闲隔离 `scripts/smoke_stage1.py`（`12.21s / 291 MB PASS`）
- [x] 全仓 `zxc format --check`、7 清单 `--report-unreferenced --workspace --fail-on-findings`（`unref == 0`）、`check_repo_rules.py --base HEAD --check-serve`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`
- [x] 更新 `docs/todos_self_hosted.md`（勾选 `[x] GS-4`、`[x] GS-1..4`、`[x] DX-131`、`[x] DX-125`、`[x] DX-133`）、`docs/自举执行计划/waves/wave-725.md` 与 `docs/自举执行计划/HANDOFF.md`，全量提交并推送 `origin/master`
