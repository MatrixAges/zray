# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, `12,788,336 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-506.md](waves/wave-506.md)：对照 [plan-506.md](plans/plan-506.md) 完成 `STD-PA`（`STD-PA-1..3`）——移除 `std:path/posix`、`std:path/win32` 与 `std:url` 对外 `Platform` 枚举/字段/入参并收口至按目标 OS 自动适配的 `std:path` 与 `std:url`，同步迁移 `packages/test/` 平台感知调度与双平台内部 Zig 单测并修复 `ChecksumWriter.rebase`；`test-standard-path`、`test-standard-runtime` (54/54)、`test-url-file`、`test-url-api-resources`、`test-url-api-library` (5435/5435)、`test-url-api-native` (5435/5435)、`packages/compiler` 单测、`w506-stage1` `12.42 MB`、`STAGE1_SMOKE=PASS wall=11.85s max_rss=320MB` 与全部静态规则全绿，`todos_self_hosted.md` 已勾选 `[x] STD-PA`。

## Next Queue

1. **立即推进 `ST-3`（新建 `plan-507.md`，[方案](../../zx_simd_toolchain_plan.md) · [基准套件](../../../skills/simd-toolchain-benchmark/SKILL.md)）**：
    - 在纯 ZX 落地 `std:hash` (`rapidhash` V3 16B/64B/短输入内核，复用 `SJ-1` `mulWide64` 与 `readU64Le`/`readU32Le`) 并在编译器词法前端落地 SWAR `u64` 关键字查找，在空闲隔离下达到同机 `zsimd` `>= 94%`（`<= 6%` 误差）；随后依次完成 `ST-4..6`、`ST-7..10` 与 `ST-11..12`。
2. 完成 `ST` 后，按 [todos_self_hosted.md](../../todos_self_hosted.md) 继续完成 `SH-0..6`、`FS-1..5` 与 `CB-3`。
