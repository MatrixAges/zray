# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w407-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,604,016 B`, `Segment __TEXT=13,398,459 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `bd12ee512fe0ae37032168a64076d8442cb55e3c8749cf02b979cdf247df933b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-416.md](waves/wave-416.md)：完成 `H-barrel-5` 并勾选 `[x] H-barrel-5` 与 `[x] H-barrel`——`zxc lint` 6 条 barrel 规则升级为阻断式 `error[barrel]`（exit 1），`scripts/check_repo_rules.py` 启用 `check_core_barrel_rules` 静态硬门禁与 `test_repo_rules.py`（32 tests OK），同步 `rules/代码规范.md` 与 `packages/skills/rx/编码约定.md`；7 包 `zxc lint --no-comments` 全 `exit=0` 且 `0 barrel_findings`，`w416-stage1` `12.97 MB`（`Segment __TEXT=13,400,667 B < 13,418,496 B`）、`smoke_stage1.py` `wall=9.21s max_rss=280MB`、`test-shortcut-lint`/`test-semantic-lint` 全绿、`TIER1_VERIFY=PASS (12/12, 104.0s)`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`S2-rev` 第二波（立即开工，接续已完成第一波 [wave-403.md](waves/wave-403.md)，见 [zx_state_hooks_plan.md](../zx_state_hooks_plan.md) §15.3）**：
    - 基于当前 `stage0` 迁移 `cli`/`compiler`/`genz`/`test` 中的 `useFs`/`useClock`/`useHttp`/`useProcess`/`useEnv`/`useChildProcess`/`useRandom`/`useLogger`/`useBlake3` 为直接 Effect Module 调用（先小范围试点再扩面），清理冗余 `{ fs: Fs }` 输入透传与纯 `useFs()` 包装，从 `packages/std/interfaces/**` 删除这些无参能力 hooks（保留 `export declare capability`、`std:random`、`std:log` 与 `useRequest`/`useSignal`/`useDeadline`）并精简 `S3` `.zig`，全部 Tier 2 验收通过后晋升干净 `stage0` 并勾选 `[x] S2-rev`。
2. **S4 → S5 → S6**：按 [todos_self_hosted.md](../todos_self_hosted.md) 与修订后的直调规范依次推进（注意 `S3`/`S4` 示例均使用直调效应模块写法）。
3. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
