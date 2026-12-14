# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w407-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,604,016 B`, `Segment __TEXT=13,398,459 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `bd12ee512fe0ae37032168a64076d8442cb55e3c8749cf02b979cdf247df933b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-413.md](waves/wave-413.md)：完成 `H-barrel-3c` 并勾选 `[x] H-barrel-3`——解耦 `compiler` 最后 29 个单目录环（33 项迁移 + `semantic/types/hash_index` 改名 + `core/constant/index.zx` 与 `lint/source` 补齐 + 23 新 `compiler` barrel，Tarjan SCC=0），`compiler prefer-barrel-import 226 -> 0`（`core`/`lint`/`pkgs`/`std`/`genz`/`compiler` 全部清零，7 包 `.zx barrel-explicit-index = 0`）；`w413-stage1` `BIN=12.97 MB`（`Segment __TEXT=13,400,683 B < 13,418,496 B`）、`smoke_stage1.py` `wall=9.95s max_rss=281MB`、`4-manifest ownership total=0`、`TIER1_VERIFY=PASS (12/12, 254.2s)`、`test-shortcut-lint`/`test-semantic-lint` 全绿、`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0)`。

## Next Queue

1. **`H-barrel`（置顶于 `S2-rev` 第二波之前，见 [zx_barrel_lint_and_remediation_plan.md](../zx_barrel_lint_and_remediation_plan.md)）**：
    - **`H-barrel-4`（立即开工）**：清理现存 42 个历史 RX 别名跳板 `index.zx`（`cli`、`genz`、`compiler`）、20 个 `< 2` 来源空壳（`core/row_buffer`、`cli`、`genz`、`compiler`）、76 处 RX `/index`、187 处 RX `index.*` 自引，并清零剩余 `no-barrel-bypass`（`cli` 56 / `genz` 52 / `compiler` 33）与 `cli` 末尾 `4` 处 `prefer-barrel-import`。
    - **`H-barrel-5`**：确认全仓 7 核心包 0 条 `warning[barrel]` 后升级为阻断式 `error[barrel]`，在 `scripts/check_repo_rules.py` 启用静态硬门禁并同步 `rules/代码规范.md` 与用户文档。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
