# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w386-stage3/bin/zxc-bootstrap` (`12.72 MB`, `13,341,360 B`)
- **SHA-256**: `ce0e2b50417a1b702185c4f23e299cd6fa16b94959966c2ce23da5b90db455fc`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-395.md](waves/wave-395.md)：完成 `H-C2` 与 `H-C` 全项收口（清零 `packages/genz/` 361 文件 462 处注释及 `core/interfaces/memory/types.d.zx`，在 `check_repo_rules.py` + `test_repo_rules.py` 启用词法级核心包零注释硬门禁，勾选 `[x] H-C`）；`smoke=8.75s/279MB/12.99MB`、`Tier 1 12/12`、`test_repo_rules 29/29`、7 核心包 12,563 文件 `--no-comments` 全零、`unref=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **H-B1 → H-B2（退役 `b"..."` 字面量，见 [zx_code_hygiene_retire_b_comments_lines_plan.md](../../zx_code_hygiene_retire_b_comments_lines_plan.md)）**：
    - **H-B1**：补齐 `string -> u8[]` 零拷贝隐式视图边界并更新 `lint` 规则（移除强制 `b"..."`），全仓结构化清零 `cli`/`pkgs`/`compiler`/`core`/`genz`/`lint`/`test` 约 2,220 处 `b"..."`。
    - **H-B2**：从编译器（lexer/parser/analyzer/RX）与 `lint` 彻底移除 `ByteString` 语法、同步文档与测试并启用禁 `b"..."` 门禁，Tier 2 晋升干净 `stage0`。
2. **H-L**：清零全仓超 360 行 `.zx` 文件（按职责拆分，禁机械切片/去空行）并启用 `scripts/check_repo_rules.py` 360 行硬门禁。
3. **S2-rev（紧接 `H-clean`，早于 `S4/S5/S6`，严格分两波完成）**：
    - **第一波**：编译器支持 `export declare capability` Effect Module 直调、放开普通 ZX 辅助模块与 `if`/`loop` 内调用、`<Provider>` 按 effect 行静态单态化，补正反例与 E2E 并同步恢复 `calc.zx`/`boot_cold` E2E 基线后 Tier 2 晋升 `stage0`。
    - **第二波**：全仓迁移并删除无参能力 `use*` hooks，同时梳理精简 `S3` 新增冗余 `.zig`，再次 Tier 2 晋升 `stage0`。
4. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
