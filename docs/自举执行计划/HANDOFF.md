# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w544-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,603,936 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `62f92f65c1f56b8c54448842ad7cd8681239a1bd62e68369b63a0df6794e940e`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有构建/测试/冒烟命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则。

## Latest Completed Wave

- [wave-544.md](waves/wave-544.md)：完成 `DX-6(2)`（删 `napi` 死代码并迁 `declarations` 至纯 ZX、删重复 `core/src/utf8.zig`）、`M1`（全套 `std:sys/*` 解耦闭环）与全部 `FS-3` 9 个系统/IO/密码学标准库纯 ZX 迁移并物理删旧高层 Zig，同时完成过去 5 笔提交与工作区深度审查的全部缺陷修复（`.zxcir` 跨库 `std:*` 名义来源与能力方法去重、Debug IR `$lref.` 校验、`source_capabilities` 别名冲突、`http_std` 重定向总超时与 3xx 丢弃响应体、`blake3` 纯函数副作用、7 组标准库测试迁移）。晋升三阶段逐字节不动点 `w544-stage3`（`12.97 MB`，4/4 隔离冒烟 `11.17–11.29s / 423–424 MB`）；全套 23 组回归、`unref_repo=0f/0e`、`format.mjs --check`、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`（`--wave-gate`, `prod_add=+4085`, `eff=+2062`, `PROD_ZIG NET=-1105`, `MAX_SINGLE=+34`）全绿。

## Next Queue

1. **诊断与底座收口里程碑（合并 `DX-9` + `DX-10` 一次验证提交，勿拆小碎步）**：修复多包/自举构建 `ownership-conflict` 恒报 `:1:1:` 与静态只读 `const` 误报 `SharedStorage`（收口存量 `empty_*.concat` 绕写为 `copy(x)`），消除类型失配 `expected Object, got Object` 诊断盲区、收口 `library:` 作用域重复解析并补齐 `std:bytes.lastIndexOfText` 与跨模块同名用户能力消歧。
2. **随后按既定顺序推进**：`M6-1..5` → `M5-1..3` → `M2（M2-a + M2-b，并收尾 FS-4 轨 1 的 core/src/parallel.zig）` → `M3（先方案 B）` → `M4-轻` → `SH-Phase 0`–`SH-Phase 6` → `FS-5`（含 `packages/std/src/gateway/` 1,994L 纯字节协议编解码器迁移）→ `GW-6` CI 补跑 → `CB-3` + `CB-cold-copy`（独立性能波排查 `copy_bytes.rx --no-cache` 冷构建耗时 `18.26–18.97s` 回退）。
3. **当前状态**：`w544-stage3` 已就绪，继续在本手动 `/goal` 会话内顺推后续里程碑（不新开会话）。
