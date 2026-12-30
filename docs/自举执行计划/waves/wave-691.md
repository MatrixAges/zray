# Wave 691 — `SR-4`: `redundant-manual-ref-dispose-try` 语义 Lint 与仓内规范文档同步

- **结论**：按 [plan-691.md](../plans/plan-691.md) 在 `zxc lint --semantic` 单一事实源新增 `redundant-manual-ref-dispose-try` 警告（含收窄后 `OptionalValue` 解包），并同步 `owned ref` 局部自动回收、三类 `createRef` 及包裹/自闭合 `<Provider ref>` 仓内规范文档（零触碰 `packages/website/`），正式收口 `[x] SR-1..4`。
- **Metrics**：`test-semantic-lint=PASS (13/13 suites, pitfalls_test=53/53 incl. 6 new SR-4 cases)` | `test-doc-examples=PASS (6/6, checked=105 zx=72 rx=33)` | `test-shortcut-lint=PASS` | `packages/website=untouched`
- **核心改动**：
    - `packages/lint/src/semantic/pitfalls/semantic/{model.zx,collect.zx,redundant_ref_dispose_try.zx,is_owned_ref_dispose.zx}` 与 `packages/lint/src/source.zig`：扩展已有 `ControlTable`/`TypeTable`/`External` 列透传（不改 Zig 签名），检测块内相邻 `Destructure(Capture)` + `Branch(err != null)` 仅调已注册 `owned ref` `dispose` 并原样重抛（解包类型收窄产生的 `OptionalValue`）且 `err` 仅引用 2 次的冗余手写模式。
    - `packages/test/tests/semantic_lint/pitfalls_test.ts`：扩展 `extraFiles` 与 `native_interfaces` 测试夹具，补充单/双句柄 LIFO 正例与 4 类反例（fallback 返回、额外日志、非 `dispose` 调用、直用 `try!`）。
    - `SKILL.md`、`rules/代码规范.md`、`docs/{zx_design_doc,rx_design_doc,zx_state_hooks_plan}.md`：同步 `owned ref` 零新语法局部逆序回收、`redundant-manual-ref-dispose-try`、3 类 `createRef` 及包裹/自闭合 `<Provider ref>`（含块尾与 `<Else>` 前 LIFO 清理）规范与 `片段` 示例。
- **Diff 摘要**：`SR-1..4` 全部完成并验证通过；下一步规划并启动 `LG-1..4`（ZX 极简泛型、具名多参默认导出与 Barrel 生成器再导出）。
