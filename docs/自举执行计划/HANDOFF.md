# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w403-stage3/bin/zxc-bootstrap` (`12.99 MB`, `13,620,416 B`, `Segment __TEXT=13,417,279 B`)
- **SHA-256**: `aaf8dfc76c95e95215c5ba3944c3c98a2921ea43b05ba895f4f4ae0bde27463c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-403.md](waves/wave-403.md)：完成 `S2-rev` 第一波（无状态效应模块直调 + 双形态兼容窗口 + 非 `use*` 私有纯函数/updater 硬拦截 + `<Provider>` 精确单态化 + `createRef` 直接初始化），三阶段位一致固定点晋升 `w403-stage3`（`Segment __TEXT=13,417,279 B`，`SHA-256=aaf8dfc76c95e952...`），`test-state 89/89`、`test-state-runtime 22/22`、`calc.zx` 冷/温/热 E2E、`Tier 1 12/12 PASS (657.4s)`、`CORE_LINT=PASS`、`4 manifest ownership total=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`H-barrel`（插队置顶于 `S2-rev` 之前，见 [zx_barrel_lint_and_remediation_plan.md](../zx_barrel_lint_and_remediation_plan.md)）**：
    - **`H-barrel-1`（立即开工）**：在 `zxc lint` 落地 6 条 `warning[barrel]` 规则（非当前非祖先同目录 `≥ 2` 项分散导入触发 `prefer-barrel-import`、绕过已有 `index.zx` 报 `no-barrel-bypass`、禁 `/index` 与 `./index`/`index.*` 自引、禁 `index.zx` 非 `./` 重导出且要求 `≥ 2` 来源；豁免 `./`、祖先上溯 `../` 与子目录 barrel），补齐单测与 CLI E2E，并在 `genz/src/analysis/{host/json_codec/decode/util,map_runtime/declarations/ast,store/epoch/ast}` 试点实测耗时、RSS 与 `≤ 13.00 MB` 二进制红线（当前余量仅 `~10.8 KB`）。
    - **`H-barrel-2`–`H-barrel-5`**：分批清零 `core`/`lint`/`pkgs`/`cli`/`genz`（`ast/statements/builder` 与 `ast/context` 逐个实测）、`compiler` + 20 个循环风险目录、42 个历史 RX 跳板 `index.zx`（含 20 个 `< 2` 来源空壳与 RX `/index`/`index.*`），全绿后升为阻断式 `error[barrel]` 与仓规硬门禁。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升 `w403-stage3`。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
