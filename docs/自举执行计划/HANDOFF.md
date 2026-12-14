# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w397-stage3/bin/zxc-bootstrap` (`12.99 MB`, `13,620,416 B`, `Segment __TEXT=13,414,554 B`)
- **SHA-256**: `5fc524b1b250ae62a2e2f2b966bee4297d955fe1b15e5980f22b7882718ceb4b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-401.md](waves/wave-401.md)：完成 `H-L3b`（拆清 `store/epoch/` 最后 3 个超长文件 `reader.zx`/`promote_slice.zx`/`promote.zx`，并用 `promote_base.zx`/`reader_common.zx` 收敛前言，15 个改创 `.zx` 均 `≤ 354L` 无 `--max-lines` 通过 `zxc lint --no-comments`；`store/` 清零，全仓超 360 行非 `.d.zx` 降至 **7**，均位于 `host/json_codec/decode/`）；`smoke=8.38s/279MB/12.99MB`（`bootstrap-stage __TEXT=13,416,650 B`）、`test-stores`/`test-state`/`test-state-runtime 21/21` PASS、`Tier 1 12/12 PASS (295.6s)`、`4 manifest ownership total=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **H-L4（清零最终 7 个 `host/json_codec/decode/` 超 360 行 `.zx` 文件并封口门禁，见 [zx_code_hygiene_retire_b_comments_lines_plan.md](../../zx_code_hygiene_retire_b_comments_lines_plan.md) §5）**：
    - `packages/genz/src/analysis/host/json_codec/decode/` 7 文件（`integer_decimal.zx` 718L、`integer_decimal_scan.zx` 821L、`number_scan_unquoted.zx` 474L、`object_open.zx` 387L、`string.zx` 592L、`string_escape.zx` 757L、`string_unicode.zx` 696L）。
    - 在 `scripts/check_repo_rules.py` 启用核心包非 `.d.zx` `.zx ≤ 360` 行硬门禁并全量跑 7 核心包默认 `zxc lint --no-comments`，随后勾选 `[x] H-L` / `[x] H-clean`。
2. **S2-rev（紧接 `H-clean`，早于 `S4/S5/S6`，严格分两波完成）**：
    - **第一波**：编译器支持 `export declare capability` Effect Module 直调、放开普通 ZX 辅助模块与 `if`/`loop` 内调用、`<Provider>` 按 effect 行静态单态化，补正反例与 E2E 并同步恢复 `calc.zx`/`boot_cold` E2E 基线后 Tier 2 晋升 `stage0`。
    - **第二波**：全仓迁移并删除无参能力 `use*` hooks，同时梳理精简 `S3` 新增冗余 `.zig`，再次 Tier 2 晋升 `stage0`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
