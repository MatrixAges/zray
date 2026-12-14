# Wave 396: H-B1 补齐 string->u8[] 边界、过渡 lint 废弃与全仓 b"..." 清零

**结论**：完成 `H-B1` 全项实施——补齐 [conditional.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/expressions/hints/conditional.zx) 对 `string -> u8[]` / `u8[]?` 三元分支期望类型推断，将 [byte_literal.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/syntax/style/shortcut/byte_literal.zx) 与 [std_call.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/lint/src/syntax/style/shortcut/std_call.zx) 改造为 `b"..."` 过渡期废弃规则并更新测试，先后试点 `cli`/`lint` 与扩面迁移 `compiler`/`genz` 全部 `b"..."` 字面量（7 核心包存量归零，含 1 处 `b"."[0]` 改写为 `'.'` 及 `stage0` 所需的 10 处 `: u8[]`/`: u8[][]` 显式标注）；全量验证与门禁通过。

- **Smoke**: `bin=12.99 MB`（`13,620,416 B`，`Segment __TEXT=13,417,953 B`，低于 819 页边界 `543 B`），`wall=8.85s`，`max_rss=280MB`
- **Verify**: `Tier 1 12/12 PASS (502.3s)`, `test-literals-patterns` + `test-shortcut-lint` PASS, 7 核心包源码 `zxc lint --no-comments --max-lines 0` `exit=0`, `unref=0`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **`string -> u8[]` 边界与单测**：修正 `hints/conditional.zx` 在 `cond ? "yes" : bytes_val` / `opt_bytes` 场景下优先向 `u8[]` 分支对齐，并在 [literals_patterns_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/language/literals_patterns_test.zig) 补充 `??`、`? :`、混合列表、局部 `const` 传递与 `@as([]const u8, ...)` 零拷贝断言。
- **过渡期 `lint` 与全仓 `b"..."` 清零**：`byte_literal.zx` 改为拦截 `ExprKind.ByteString` 并放行 `"..." .bytes`，同步更新 `std_call.zx` 与 [shortcut_lint_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ergonomics/shortcut_lint_test.zig)；试点迁移 `cli`/`lint`（25 文件 126 处）并扩面迁移 `compiler`/`genz`（404 文件 2,108 处字符串 + 1 处字符），经 `zxc fmt --write` 与逐字扫描确认核心包 `0` 处 `b"..."` 残留。
- **Diff**: 434 个文件变更（`EFF_RX_ZX +7`, `raw +2242/-2230 net +12`, `new_files=0`），生产 `.zig` `+0 -0`，`SEED_NET=+0`。
