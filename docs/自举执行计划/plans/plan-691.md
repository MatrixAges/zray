# Plan 691 — `SR-4`: `redundant-manual-ref-dispose-try` 语义 Lint 与仓内规范文档同步

> 前置条件：`SR-3`（`cce400047`，`w690-stage3` SHA-256 `334895dc…`）已提交推送且全绿。
> 范围红线：**严禁触碰 `packages/website/`**（官网不在任务范围内）；`zxc lint` 仅在 `packages/lint/src/` 单一事实源实现。

## 并发轨道与互斥 `--owns`

- **轨道 A（`SR-4 Semantic Lint Author`，`Gemini Helium (XHigh)`）**
    - `--owns`: `packages/lint/src/semantic/pitfalls/semantic/`, `packages/lint/src/source.zig`, `packages/test/tests/semantic_lint/pitfalls_test.ts`
    - [x] 扩展 `packages/lint/src/semantic/pitfalls/semantic/model.zx`，补充 `control_block_first`、`control_block_count`、`control_destructure_values`、`control_destructure_first`、`control_destructure_count`、`control_destructure_symbols`、`control_branch_conditions`、`control_branch_yes`、`control_branch_no`、`control_results`、`type_first`、`type_second`、`type_names`、`type_children`、`ext_exports`、`ext_members` 字段。
    - [x] 在 `packages/lint/src/source.zig` 的 `collectPitfallSemanticHints` 中从已有 `control`/`types`/`functions.external` 参数填充新增字段（不改动 Zig 函数签名及 `shortcuts.zig`）。
    - [x] 新增 `packages/lint/src/semantic/pitfalls/semantic/redundant_ref_dispose_try.zx` 与 `is_owned_ref_dispose.zx`（含收窄后 `OptionalValue` 解包），检测块内相邻的 `Destructure(Capture)` + `Branch(err != null)`（空 `else`、`then` 分支至少 2 条语句、前导语句全为已注册单参 `owned ref` `dispose` 调用、末句 `Result` 原样重抛 `err`、且 `err` 在 `expr_kinds` 中仅被引用 2 次），并在 `collect.zx` 中汇合结果。
    - [x] 在 `packages/test/tests/semantic_lint/pitfalls_test.ts` 添加 `redundant-manual-ref-dispose-try` 正例（单/双 `owned ref` LIFO `dispose` + `throw err`）与反例（fallback 返回、错误分支含额外日志/非 `dispose` 调用、直接使用 `try!`）。

- **轨道 B（`SR-4 Internal Docs Author`，`Gemini Helium (XHigh)`）**
    - `--owns`: `SKILL.md`, `rules/代码规范.md`, `docs/zx_design_doc.md`, `docs/rx_design_doc.md`, `docs/zx_state_hooks_plan.md`
    - [x] 同步更新 `owned ref` 零新语法局部自动逆序回收（`defer`/`errdefer`、提前 `dispose`、`copy`/`use-after-dispose`/`sync: false` 拦截、`redundant-manual-ref-dispose-try` lint 提示）。
    - [x] 同步更新 `createRef<RefType>({ dispose })`（0B 全局）、带参 `createRef({ init: (arg: T) => ..., dispose })` 以及 RX `<Provider ref="...">` 的包裹式与自闭合 `<Provider ... />` 写法（4 种模式、块末与 `<Else>` 前 LIFO 销毁）和静态检查规则（`useRef` 未覆盖、`useEffect` 悬垂捕获、`<Parallel>` `sync` 约束）。
    - [x] 保证 `rules/` 与 `docs/{zx,rx}_design_doc.md` 内所有新增 `zx`/`rx` 代码块零注释、4 空格缩进、排版合规，跨文件片段在标题中标注 `片段` 以通过 `test-doc-examples`。

## 主控串行验收与收口

- [x] 审查两条轨道 diff 并终止已完成子代理。
- [x] 使用 `w690-stage3` 重建根 `ReleaseFast` `zxc` 并同步到 `packages/cli/zig-out/bin/zxc`。
- [x] 串行执行 `packages/test` `test-semantic-lint`、`test-doc-examples` 与 `test-shortcut-lint` 全绿（`pitfalls_test 53/53`、`doc_examples_drift 6/6`）。
- [x] 通过 `format:zray:check`、`audit_wave.py --diagnosis-gate --check-serve`、`check_repo_rules.py`、`git diff --check`。
- [x] 勾选 `docs/todos_self_hosted.md` 中 `SR-4` 及 `SR-1..4` 总表/分组标题，写入 `wave-691.md`、更新 `HANDOFF.md`，提交并推送。
