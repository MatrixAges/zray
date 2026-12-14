# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w397-stage3/bin/zxc-bootstrap` (`12.99 MB`, `13,620,416 B`, `Segment __TEXT=13,414,554 B`)
- **SHA-256**: `5fc524b1b250ae62a2e2f2b966bee4297d955fe1b15e5980f22b7882718ceb4b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-397.md](waves/wave-397.md)：完成 `H-B2` 与 `H-B` 收口（编译器与 `lint` 彻底移除 `ByteString` 语法，启用 `check_repo_rules.py` 核心包零 `b"..."` 门禁，更新测试并同步设计/规范文档，三阶段全冷固定点 `w397-stage1 == w397-stage2 == w397-stage3` 晋升新 `stage0`，勾选 `[x] H-B`）；`smoke=8.38s/279MB/12.99MB`、`Tier 1 12/12`、`Tier 2` 套件全过、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **H-L（`.zx` 360 行硬上限收口，见 [zx_code_hygiene_retire_b_comments_lines_plan.md](../../zx_code_hygiene_retire_b_comments_lines_plan.md) §5）**：
    - 清零全仓超 360 行非 `.d.zx` `.zx` 文件（按职责拆分，禁机械切片/去空行），启用 `scripts/check_repo_rules.py` `.zx ≤ 360` 行硬门禁并禁用常规 `--max-lines` 绕过，勾选 `[x] H-L` 与 `[x] H-clean`。
2. **S2-rev（紧接 `H-clean`，早于 `S4/S5/S6`，严格分两波完成）**：
    - **第一波**：编译器支持 `export declare capability` Effect Module 直调、放开普通 ZX 辅助模块与 `if`/`loop` 内调用、`<Provider>` 按 effect 行静态单态化，补正反例与 E2E 并同步恢复 `calc.zx`/`boot_cold` E2E 基线后 Tier 2 晋升 `stage0`。
    - **第二波**：全仓迁移并删除无参能力 `use*` hooks，同时梳理精简 `S3` 新增冗余 `.zig`，再次 Tier 2 晋升 `stage0`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
