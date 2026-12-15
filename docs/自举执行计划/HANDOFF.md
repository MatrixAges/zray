# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w407-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,604,016 B`, `Segment __TEXT=13,398,459 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `bd12ee512fe0ae37032168a64076d8442cb55e3c8749cf02b979cdf247df933b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-415.md](waves/wave-415.md)：完成 `H-barrel-4b` 并勾选 `[x] H-barrel-4`——清零 `packages/cli` 余留全部 `329` 条 `warning[barrel]`（3 处特殊目录 + 5 个多调用目录合规 `index.zx`/`ops.zx` + 23 个 RX 跳板重命名 `ops.zx` + 120 处 `.rx` 引用更新），至此 `core`/`lint`/`pkgs`/`std`/`genz`/`compiler`/`cli` 全仓 7 包 `zxc lint --no-comments` 实现 **`0` barrel 警告**；`w415-stage1` `BIN=12.97 MB`（`Segment __TEXT=13,400,667 B < 13,418,496 B`）、`smoke_stage1.py` `wall=9.19s max_rss=281MB`、`8-manifest ownership total=0`、`TIER1_VERIFY=PASS (12/12, 103.8s)`、`test-shortcut-lint`/`test-semantic-lint` 全绿、`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, ptrCast=+0, bad_mem=0)`。

## Next Queue

1. **`H-barrel-5`（立即开工收官 `H-barrel`）**：
    - 将 6 条 `warning[barrel]` 升级为阻断式 `error[barrel]`（`zxc lint` 退出 1），更新 `packages/test` 单测与 E2E、在 `scripts/check_repo_rules.py` 启用仓规硬门禁，同步 `rules/代码规范.md` 与 `packages/skills/rx/编码约定.md`（用户文档禁泄内部路径），全部验证通过后勾选 `[x] H-barrel-5` 与 `[x] H-barrel`。
2. **S2-rev（紧接 `[x] H-barrel` 收口后，分两波完成，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（已完成，见 [wave-403.md](waves/wave-403.md)）**：编译器直调支持、双形态窗口与 Tier 2 晋升。
    - **第二波（紧接 `[x] H-barrel` 收口后执行）**：迁移全仓直调、删 `packages/std` 无参能力 `use*` hooks 并精简 `S3` `.zig`，再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进。
