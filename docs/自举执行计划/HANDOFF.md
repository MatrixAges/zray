# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w407-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,604,016 B`, `Segment __TEXT=13,398,459 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `bd12ee512fe0ae37032168a64076d8442cb55e3c8749cf02b979cdf247df933b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-409.md](waves/wave-409.md)：完成 `H-barrel-2d`——解遮蔽建桶 `core/column_view/list`（1 桶）、补齐 12 个 `execution.json` 专属 `lowering_host` 目录桶、拆分 `analysis/{types,construction,state/list}`（3 桶）并改名同层移出 17 个非环遮蔽 `genz` 目录（共 33 新桶），`genz prefer-barrel-import 122 -> 59`、`genz no-barrel-bypass = 52`、`.zx barrel-explicit-index = 0`；`w409-stage1` `Segment __TEXT=13,405,771 B < 13,418,496 B`、`smoke_stage1.py` `wall=8.93s max_rss=280MB`、`4-manifest ownership total=0`、`TIER1_VERIFY=PASS (12/12, 633.2s)`、`test-shortcut-lint`/`test-semantic-lint` 全绿、`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0)`。

## Next Queue

1. **`H-barrel`（置顶于 `S2-rev` 第二波之前，见 [zx_barrel_lint_and_remediation_plan.md](../zx_barrel_lint_and_remediation_plan.md)）**：
    - **`H-barrel-2e`（立即开工）**：依托 `w407-stage3` 拆解余留 `14` 个 `genz` 环风险目录（含 `ast/statements` 21 处、`uniqueness/order` 8、`store/transaction` 6、`order/walk` 5、`function/updates` 3 等，含 `order/walk.zx` 去遮蔽）清零最后 `59` 条 `genz prefer-barrel-import` 并勾选 `[x] H-barrel-2`。
    - **`H-barrel-3`–`H-barrel-5`**：分批清零 `compiler`（240 目录）+ 环风险目录、42 个历史 RX 跳板 `index.zx`（含 20 个 `< 2` 来源空壳与 RX `/index`/`index.*`），全绿后升为阻断式 `error[barrel]` 与仓规硬门禁。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
