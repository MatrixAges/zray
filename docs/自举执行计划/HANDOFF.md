# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w386-stage3/bin/zxc-bootstrap` (`12.72 MB`, `13,341,360 B`)
- **SHA-256**: `ce0e2b50417a1b702185c4f23e299cd6fa16b94959966c2ce23da5b90db455fc`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-394.md](waves/wave-394.md)：完成 `H-C1`（新增 `--no-comments` / `--allow-comments`、`pkg.yaml` `lint.no_comments` 继承与 `packages/lint/src/comments/` 词法级 ZX/RX 注释扫描，清空 `cli`/`compiler`/`core`/`lint`/`std/interfaces` 43 个非 `genz` 核心文件注释）；`smoke=9.79s/280MB/12.99MB`、`Tier 1 12/12`、`inspect_test 404/404`、`semantic_lint 6 suites PASS (comments 15/15)`、`unref=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **H-C2（紧接收口 `H-C`，见 [zx_code_hygiene_retire_b_comments_lines_plan.md](../../zx_code_hygiene_retire_b_comments_lines_plan.md)）**：语义审查并清零 `packages/genz/` 361 个 `.zx` 文件存量注释（以“代码即注释”保意，注意维持 `zxc-bootstrap <= 12.99 MB`），在 `scripts/check_repo_rules.py` + `test_repo_rules.py` 启用全仓核心包零注释词法门禁，确认 `zxc lint --no-comments --max-lines 0` 与 6 清单等价后勾选 `[x] H-C`。
2. **H-B1 → H-B2 → H-L**：清零 2,220 处 `b"..."` 与退役 `ByteString`（`H-B2` 晋升 `stage0`）→ 清零超 360 行 `.zx` 文件并启用 360 行门禁（`H-L`）。
3. **S2-rev（紧接 `H-clean`，早于 `S4/S5/S6`，严格分两波完成）**：
    - **第一波**：编译器支持 `export declare capability` Effect Module 直调、放开普通 ZX 辅助模块与 `if`/`loop` 内调用、`<Provider>` 按 effect 行静态单态化，补正反例与 E2E 并同步恢复 `calc.zx`/`boot_cold` E2E 基线后 Tier 2 晋升 `stage0`。
    - **第二波**：全仓迁移并删除无参能力 `use*` hooks，同时梳理精简 `S3` 新增冗余 `.zig`，再次 Tier 2 晋升 `stage0`。
4. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
