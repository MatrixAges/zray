# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w386-stage3/bin/zxc-bootstrap` (`12.72 MB`, `13,341,360 B`)
- **SHA-256**: `ce0e2b50417a1b702185c4f23e299cd6fa16b94959966c2ce23da5b90db455fc`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-396.md](waves/wave-396.md)：完成 `H-B1` 全项（修补 `hints/conditional.zx` `string -> u8[]` 三元分支期望，过渡期 `lint` 拦截 `b"..."`，试点 `cli`/`lint` 并扩面迁移 `compiler`/`genz` 全部 2,235+ 处 `b"..."` 至核心包清零，更新并验证语言/lint 回归测试）；`smoke=8.85s/280MB/12.99MB`（`__TEXT=13,417,953 B`）、`Tier 1 12/12`、`test-literals-patterns` & `test-shortcut-lint` PASS、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **H-B2（紧接收口退役 `b"..."` 与 Tier 2 `stage0` 晋升，见 [zx_code_hygiene_retire_b_comments_lines_plan.md](../../zx_code_hygiene_retire_b_comments_lines_plan.md) §4.2）**：
    - 从编译器（lexer/parser/AST/analyzer/RX）与 `lint`（`atom.zx`、删过渡 `byte_literal.zx`）彻底移除 `ByteString` 语法，更新 `literals_patterns_test.zig` 验证 `b"..."` 被语法拒绝并同步设计/规范文档，添加 `b"..."` 仓规门禁，完成 Tier 2 三阶段不动点晋升新 `stage0` 并勾选 `[x] H-B`。
2. **H-L**：清零全仓超 360 行非 `.d.zx` `.zx` 文件（按职责拆分，禁机械切片/去空行）并启用 `scripts/check_repo_rules.py` 360 行硬门禁，勾选 `[x] H-L` 与 `[x] H-clean`。
3. **S2-rev（紧接 `H-clean`，早于 `S4/S5/S6`，严格分两波完成）**：
    - **第一波**：编译器支持 `export declare capability` Effect Module 直调、放开普通 ZX 辅助模块与 `if`/`loop` 内调用、`<Provider>` 按 effect 行静态单态化，补正反例与 E2E 并同步恢复 `calc.zx`/`boot_cold` E2E 基线后 Tier 2 晋升 `stage0`。
    - **第二波**：全仓迁移并删除无参能力 `use*` hooks，同时梳理精简 `S3` 新增冗余 `.zig`，再次 Tier 2 晋升 `stage0`。
4. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
