# Wave 397: H-B2 移除 ByteString 语法、启用零 b"..." 仓规门禁与三阶段晋升 stage0

**结论**：完成 `H-B2` 与 `H-B` 全项收口——从编译器词法/语法/AST/分析器/RX 推导及 `lint`（含删除 `byte_string.zx`、`byte_literal.zx`）彻底移除 `ByteString` 与 `kind_byte_string`；在 [check_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/check_repo_rules.py) 启用核心包词法级零 `b"..."` 硬门禁并补充 [test_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/test_repo_rules.py) 单测；同步更新测试与设计/规范文档；执行全冷三阶段自编译达成位一致固定点并晋升 `w397-stage3` 为新 `stage0`，勾选 [todos_self_hosted.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_self_hosted.md) `H-B`。

- **Smoke**: `bin=12.99 MB`（`13,620,416 B`，`Segment __TEXT=13,414,554 B`，较上波净降 `-3,399 B`），`wall=8.38s`，`max_rss=279MB`
- **Boot**: `79.90s / 80.86s / 81.57s`（`max_rss=1110.4–1110.6 MiB`，`w397-stage1 == w397-stage2 == w397-stage3`，SHA-256 `5fc524b1b250ae62a2e2f2b966bee4297d955fe1b15e5980f22b7882718ceb4b`），8 清单生成物（`compiler` + `cli` 共 10,802 `.zig`）零差异
- **Verify**: `Tier 1 12/12 PASS (224.7s)`, `test-literals-patterns`/`test-shortcut-lint`/`test-ergonomics`/`test-build-modes` PASS, `test_repo_rules 30/30 OK`, 7 核心包 `zxc lint --no-comments --max-lines 0` `exit=0`, `ownership total=0`, `unref=0`, `REPO_RULES=PASS`, `AUDIT=PASS`

## 核心改动

- **彻底移除编译器与 `lint` `ByteString` 管线**：清理 `lexer/{advance,begin,const,finish,model,string,token_kind,token_model}.zx`、`parser/{expressions/{grammar/literal,state/model},syntax/program/view/expression}.zx`、`parse.zig`/`module_result.zig`、`core/src/{ast,syntax}.zig`、`analyzer/{expressions/{leaf,hints/conditional},source/literal}.zx`、`rx/analysis/inference/expr/leaf/leaf_prepare.zx` 及 `lint/src/syntax/{atom,style/shortcut/check_node}.zx`，物理删除 `byte_string.zx` 与 `byte_literal.zx`，全仓 `packages/` 引用 `= 0`。
- **仓规门禁、测试与文档同步**：新增 `_scan_zx_byte_string` / `find_first_zx_byte_string` / `find_first_rx_byte_string` / `check_core_no_byte_strings`；更新 `literals_patterns_test.zig`（含 `b"..."` 语法拒绝断言与 `.bytes`/零拷贝回归）、`builtin_properties_test.zig` 与 `shortcut_lint_test.zig`；同步修订 `zx_design_doc.md`、`zx_union_switch_literals_find_plan.md`、`packages/skills/rx/编码约定.md` 与 `rules/代码规范.md`。
- **Diff**: 清理并删除 `ByteString` 相关源码/测试/门禁与文档同步（生产 `.zig` `+1 -4 NET=-3`，`SEED_NET=+0`）。
