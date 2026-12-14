# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w403-stage3/bin/zxc-bootstrap` (`12.99 MB`, `13,620,416 B`, `Segment __TEXT=13,417,279 B`)
- **SHA-256**: `aaf8dfc76c95e95215c5ba3944c3c98a2921ea43b05ba895f4f4ae0bde27463c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-404.md](waves/wave-404.md)：完成 `H-barrel-1`——在 `lint`/`cli` 落地 6 条 `warning[barrel]` 规则（折叠 `deep_relative` 并裁剪 `lint_facade` 死操作，`Segment __TEXT=13,417,435 B <= 13,418,496 B`）、补齐 `barrel_lint_test.zig` + `barrel_test.ts` 并修复 `comments_test.ts` `b"..."` 遗留、完成 `genz/src/analysis/` 3 个试点目录（179 个消费者迁移、`8.22s / 279MB / 12.99MB`），`Tier 1 12/12 PASS (558.4s)`、`CORE_LINT=PASS`、`4 manifest ownership total=0`、`REPO_RULES=PASS`、`AUDIT=PASS (unref_repo=0f/0e)`。

## Next Queue

1. **`H-barrel`（置顶于 `S2-rev` 第二波之前，见 [zx_barrel_lint_and_remediation_plan.md](../zx_barrel_lint_and_remediation_plan.md)）**：
    - **`H-barrel-2`（立即开工）**：扩面清零 `core`（7 目录）、`lint`（10 目录）、`pkgs`（6 目录）、`cli`（19 目录）与 `genz` 其余目录的 `prefer-barrel-import`、`no-barrel-bypass` 及 ZX `/index`/`./index`（并在完成 `ast/statements/builder` 与 `ast/context` 后分别复测冷构建耗时、峰值 RSS 与增量重建，严格守住 `Segment __TEXT < 13,418,496 B` 红线）。
    - **`H-barrel-3`–`H-barrel-5`**：分批清零 `compiler`（240 目录）+ 20 个循环风险目录、42 个历史 RX 跳板 `index.zx`（含 20 个 `< 2` 来源空壳与 RX `/index`/`index.*`），全绿后升为阻断式 `error[barrel]` 与仓规硬门禁。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升 `w403-stage3`。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
