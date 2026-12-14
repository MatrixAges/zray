# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w403-stage3/bin/zxc-bootstrap` (`12.99 MB`, `13,620,416 B`, `Segment __TEXT=13,417,279 B`)
- **SHA-256**: `aaf8dfc76c95e95215c5ba3944c3c98a2921ea43b05ba895f4f4ae0bde27463c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-406.md](waves/wave-406.md)：完成 `H-barrel-2b`——落地 4 个零回退高扇入 `genz` 目录（`ast/statements/builder`、`printer/model`、`ast/snapshot`、`ast/fields`，合计迁移 1,840 个文件调用点，`genz prefer-barrel-import` 降至 `1,512`，`Segment __TEXT=13,417,435 B` 零增），`TIER1_VERIFY=PASS (12/12, 628.5s)`、`wall=8.74s / max_rss=280MB`、`4 manifest ownership total=0`、`test-shortcut-lint` + `test-semantic-lint` 全绿、`REPO_RULES=PASS`、`AUDIT=PASS (unref_repo=0f/0e)`；并实证定位 `ast/context` 试点突破 `__TEXT` 与触发多余 `reserve` 的根因，登记 `H-barrel-opt` 先裁不可达 barrel 导出再扩面。

## Next Queue

1. **`H-barrel`（置顶于 `S2-rev` 第二波之前，见 [zx_barrel_lint_and_remediation_plan.md](../zx_barrel_lint_and_remediation_plan.md)）**：
    - **`H-barrel-opt`（立即开工，早于 `H-barrel-2c`）**：在 `genz/compiler` 中按入口可达性裁剪未引用的 barrel 导出（阻止其进入 `TypeDefinitions.build` `abi_00` 与 `uniqueness/topology/active.zx`），解决跨清单 `__TEXT` 膨胀与多余 `reserve` 后 Tier 2 晋升新 `stage0`。
    - **`H-barrel-2c`**：依托新 `stage0` 完成 `ast/context`（含增量/RSS/体积复测）、`ast/expressions`、`ast/rows`、其余 `genz` 目录及 22 处 CLI VFS 残余后勾选 `[x] H-barrel-2`。
    - **`H-barrel-3`–`H-barrel-5`**：分批清零 `compiler`（240 目录）+ 20 个循环风险目录、42 个历史 RX 跳板 `index.zx`（含 20 个 `< 2` 来源空壳与 RX `/index`/`index.*`），全绿后升为阻断式 `error[barrel]` 与仓规硬门禁。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升 `w403-stage3`。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
