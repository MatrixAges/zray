# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w407-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,604,016 B`, `Segment __TEXT=13,398,459 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `bd12ee512fe0ae37032168a64076d8442cb55e3c8749cf02b979cdf247df933b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-407.md](waves/wave-407.md)：完成 `H-barrel-opt`——修复 `type_shards` 重扫误设 `abi_whole=true` 与隔离模式死 ABI 类型裁剪（`types.zig 1.85 MB -> 93.7 KB`，65 shards，ABI 声明 `37,828 -> 14,376`）、`uniqueness` 入口可达性裁剪（`topology/reachable.zx` + `loop_copy/analyze.zx`）并裁除 `execution_facade` 零调用 `TypeShardsBatch`/`TypeShardsFinish`，Tier 2 三阶段收敛晋升 `w407-stage3`（`Segment __TEXT=13,398,459 B`，较 `w403-stage3` 降 `18,820 B`），`TIER1_VERIFY=PASS (12/12, 211.4s)`、`test-types-sharding`/`test-ownership-contracts`（148/148）/`test-shortcut-lint`/`test-semantic-lint` 全绿、`4-manifest ownership total=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`H-barrel`（置顶于 `S2-rev` 第二波之前，见 [zx_barrel_lint_and_remediation_plan.md](../zx_barrel_lint_and_remediation_plan.md)）**：
    - **`H-barrel-2c`（立即开工）**：依托 `w407-stage3` 完成 `ast/context`（含增量/RSS/体积复测）、`ast/expressions`、`ast/rows`、其余 `genz` 目录及 22 处 CLI VFS 残余后勾选 `[x] H-barrel-2`。
    - **`H-barrel-3`–`H-barrel-5`**：分批清零 `compiler`（240 目录）+ 20 个循环风险目录、42 个历史 RX 跳板 `index.zx`（含 20 个 `< 2` 来源空壳与 RX `/index`/`index.*`），全绿后升为阻断式 `error[barrel]` 与仓规硬门禁。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
