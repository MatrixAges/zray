# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w407-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,604,016 B`, `Segment __TEXT=13,398,459 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `bd12ee512fe0ae37032168a64076d8442cb55e3c8749cf02b979cdf247df933b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-408.md](waves/wave-408.md)：完成 `H-barrel-2c`——落地 `ast/context` 试点与 102 个零环纯目录 barrel（`genz` 93、`core` 1、`lint` 1、`pkgs` 3、`cli` 4）、清理 3 处 `cli` 实绕过并在 `cli/lint/source.zig` 豁免 `index/` 命名目录的 `barrel-explicit-index` 误报（`.zx explicit-index=0`，`genz prefer-barrel-import 1,512 -> 122`，`cli 22 -> 6`）；`w408-stage1` `Segment __TEXT=13,405,819 B < 13,418,496 B`、`smoke_stage1.py` `wall=9.62s max_rss=281MB`、`4-manifest ownership total=0`、`TIER1_VERIFY=PASS (12/12, 573.0s)`、`test-shortcut-lint`/`test-semantic-lint` 全绿、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`H-barrel`（置顶于 `S2-rev` 第二波之前，见 [zx_barrel_lint_and_remediation_plan.md](../zx_barrel_lint_and_remediation_plan.md)）**：
    - **`H-barrel-2d`（立即开工）**：依托 `w407-stage3` 处理余留 `15` 个 `lowering_host` 混合清单目录（如 `analysis/types`/`analysis/construction`/`analysis/state/list` 等拆出独立子目录或隔离）、`17` 个 `<dir>.zx` 遮蔽目录、`14` 个 `genz` 环风险目录及 `core/column_view/list`（含清理 `genz` 残余 122 条 `prefer-barrel-import`），全部清零后勾选 `[x] H-barrel-2`。
    - **`H-barrel-3`–`H-barrel-5`**：分批清零 `compiler`（240 目录）+ 环风险目录、42 个历史 RX 跳板 `index.zx`（含 20 个 `< 2` 来源空壳与 RX `/index`/`index.*`），全绿后升为阻断式 `error[barrel]` 与仓规硬门禁。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
