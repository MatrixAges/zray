# Wave 580: 完成 `EX-3`（`EX-1..3` 全部收口）`expression-list` 与 `multiline-binary-expression` Lint、全仓存量清理与文档同步

**结论**：完成 `EX-3` 及整个 `EX-1..3` 专项（`--diagnosis-gate`，零新增 `.zig`、免重编 `stage0`）：在 `packages/lint/src/` 落地 `expression-list` 结构约束与 `multiline-binary-expression` 阻断规则，清零全仓 242 个文件共 524 处折行二元表达式并同步四份规范文档与示例测试，全仓 `zxc lint` 0 报错。

- **指标**：`PROD_ZIG=+0/-0`、`FILES_ZIG=0`、`SEED_NET=+0`、`unref=0f/0e`、`AUDIT=PASS PLAN=OK GATE=diagnosis`、`REPO_RULES=PASS`；全仓 `zxc lint` 0 错误（524 → 0），`pnpm run format:check` 全绿。
- **Lint 规则**：`condition/{check,const,index}.zx` 与 `syntax/style/{model,expression}.zx` 实现 90 列单行 bullet、禁止条件/表达式列表直接或间接互嵌（多行子树检测保证 `"cannot be nested"` 优先）、禁止单条退化 `( - x )` 并覆盖右结合 `coalesce` 脊柱；新增 `shortcut/multiline_binary.zx` 隔离两侧括号判定 15 类二元运算符跨行折行（零误报多行调用/括号化表达式列表/逻辑比较）。
- **全仓清理与文档**：6 轨并行清零 `cli`/`core`/`lint`/`std`/`compiler`/`genz` 共 242 文件 524 处折行二元表达式（顺带消除 4 个 `std/bytes` 微包装并拆分超长文件满足 360 行上限）；同步 `rules/代码规范.md`、`docs/zx_design_doc.md`、`rules/RX开发约定.md`、`SKILL.md` 与 `doc_examples_drift_test.ts`。
- **测试验证**：`test-expression-list` (13/13)、`test-shortcut-lint`、`test-dx123`、`packages/compiler` (395/395)、`packages/cli`、`test-standard-resources` (2,384/2,384)、`test-standard-path`、`test-process-context`、`test-child-input`、`doc_examples_drift_test.ts` (70+2) 与 `pnpm run test:rules` (45/45) 全绿；计划 [plan-580.md](../plans/plan-580.md)，pinned `stage0` 见 [HANDOFF.md](../HANDOFF.md)。
