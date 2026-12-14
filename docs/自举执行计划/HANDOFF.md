# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w407-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,604,016 B`, `Segment __TEXT=13,398,459 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `bd12ee512fe0ae37032168a64076d8442cb55e3c8749cf02b979cdf247df933b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-412.md](waves/wave-412.md)：完成 `H-barrel-3b`——修复 `cli/lint/source.zig` `./index` 子目录 barrel `barrel-self-import` 误报（+ `barrel_test.ts` 第 6 用例），适配 `cli/build/source.zig` 并完成 26 项迁移 + **40 个新 barrel**（20 无环遮蔽 + 14 SCC1/SCC2 + `backends/verilog/layout` + 5 CLI 部分拷贝目录，Tarjan SCC=0），`compiler prefer-barrel-import 300 -> 226`、`barrel-self-import 3 -> 1`、`.zx barrel-explicit-index = 0`；`w412-stage1` `BIN=12.97 MB`（`Segment __TEXT=13,400,603 B < 13,418,496 B`）、`smoke_stage1.py` `wall=9.82s max_rss=281MB`、`4-manifest ownership total=0`、`TIER1_VERIFY=PASS (12/12, 256.8s)`、`test-shortcut-lint`/`test-semantic-lint` 全绿、`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0)`。

## Next Queue

1. **`H-barrel`（置顶于 `S2-rev` 第二波之前，见 [zx_barrel_lint_and_remediation_plan.md](../zx_barrel_lint_and_remediation_plan.md)）**：
    - **`H-barrel-3c`（立即开工）**：依托 `w407-stage3` 消环并建桶 `compiler` 剩余 **29 个**单目录环目录（28 无遮蔽 + 1 遮蔽 `traversal/walk`，主要含 `analyzer/source`、`collections/building`、`verification/scalar`、`runtime/snapshots`、`statements/scopes`、`inference/fields`、`schema/tree` 等），将 `compiler prefer-barrel-import` 从 `226` 清零至 `0` 并勾选 `[x] H-barrel-3`。
    - **`H-barrel-4`–`H-barrel-5`**：清理 42 个历史 RX 别名跳板 `index.zx`、20 个 `< 2` 来源空壳、76 处 RX `/index`、187 处 RX `index.*` 及剩余 `no-barrel-bypass`（`cli` 56 / `genz` 52 / `compiler` 33）与 `cli` 末尾 `prefer-barrel-import`（4 处），7 包 0 警告后升为阻断式 `error[barrel]` 与仓规硬门禁。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
