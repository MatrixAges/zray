# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w407-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,604,016 B`, `Segment __TEXT=13,398,459 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `bd12ee512fe0ae37032168a64076d8442cb55e3c8749cf02b979cdf247df933b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-414.md](waves/wave-414.md)：完成 `H-barrel-4a`——清零 `core`（`1 -> 0`）、`compiler`（`41 -> 0`）与 `genz`（`164 -> 0`）共 `206` 条剩余 `warning[barrel]`（`core`/`lint`/`pkgs`/`std`/`genz`/`compiler` 均已全面归零，`unref=0`）；`w414-stage1` `BIN=12.97 MB`（`Segment __TEXT=13,400,667 B < 13,418,496 B`）、`smoke_stage1.py` `wall=9.88s max_rss=282MB`、`4-manifest ownership total=0`、`TIER1_VERIFY=PASS (12/12, 215.0s)`、`test-shortcut-lint`/`test-semantic-lint` 全绿、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`H-barrel`（置顶于 `S2-rev` 第二波之前，见 [zx_barrel_lint_and_remediation_plan.md](../zx_barrel_lint_and_remediation_plan.md)）**：
    - **`H-barrel-4b`（立即开工）**：清理 `packages/cli` 剩余 **`329`** 条 `warning[barrel]`（30/31 历史 RX 跳板及 `< 2` 来源 `index.zx`、109 处 RX `barrel-self-import`、71 处 RX `barrel-explicit-index`、56 处 `no-barrel-bypass`、4 处 `prefer-barrel-import`），顺带核查跨包 VFS `no-barrel-bypass`，全部清零后勾选 `[x] H-barrel-4`。
    - **`H-barrel-5`**：确认全仓 7 核心包 0 条 `warning[barrel]` 后升级为阻断式 `error[barrel]`，在 `scripts/check_repo_rules.py` 启用静态硬门禁并同步 `rules/代码规范.md` 与用户文档。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
