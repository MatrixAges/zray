# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w546-stage3/bin/zxc-bootstrap` (`13.04 MB`, `13,670,224 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `2750cf9af70fdb1a689267b5dda77bf4d44034ce1cd311fb857f77c8b95c52f1`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有构建/测试/冒烟命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则。

## Latest Completed Wave

- [wave-546.md](waves/wave-546.md)：合并完成 `M6` 高频迁移人体工学语言特性里程碑（`M6-1` `loop`/`walk` 表达式级 `Throw`/`noreturn`、`M6-2` 0 参数私有纯函数、`M6-3` 三词法器支持 `0b`/`0o`/`\0`/`\xNN`/`'\0'` 与 `InvalidUtf8` 防崩溃、`M6-4` 对称整数/浮点转换内建、`M6-5` `u8[] == u8[]` / `!=` 零拷贝比较）并顺修 CT-1 `pub const` 冗余 `comptime`、`mixed` `Cursor.remap` `type_epoch` 失步与 `genz` `Members`/`LoopParams` OOM 展开崩溃。晋升三阶段逐字节不动点 `w546-stage3`（`13.04 MB`，隔离冒烟 `11.33s / 427 MB`）；17 组定向与核心回归、`unref_repo=0f/0e`、`format.mjs --check`、`REPO_RULES=PASS`、`AUDIT=PASS`（`--diagnosis-gate`）全绿。

## Next Queue

1. **`M5` + `DX-11` + `DX-12` 零语法 `genz`/编译器自动区域回收与稳健性合并里程碑（`--diagnosis-gate`，零新公开语法）**：`M5-1`（`zx_abi.zx.Arena` 增 `reset(limit)` + 1 KiB 小栈快路径并修 `placement_call.zx` 对不分配函数误建）、`M5-2`（修 `placement_observes.zx:60-71` 只读外部/IO 参数误标 `Use.Escape` 与 RX `<Loop>` 0% 生效）、`M5-3`（确认 5 处跨请求/驻留缓存交由 `State`/`M2-b`）、`DX-11`（`copy(x)` 纯标量聚合与外层骨架浅拷贝快路径 + 收口 20 处 `empty_*.concat` + 精简 `cli/build/source.zig` 目录拷贝）、`DX-12`（收口 `expression_map.zig:66` 零分配回退与 `mixed/` 统一类型表失效/`type_epoch` 入口）。
2. **随后按既定顺序推进**：`M2（M2-a + M2-b，并收尾 FS-4 轨 1 的 core/src/parallel.zig）` → `M3（方案 B 补 "c:" + translate-c E2E 测试）` → `M4-轻（泛化 <Provider> 单态化）` → `SH-Phase 0`–`SH-Phase 6`（`--wave-gate`）→ `FS-5`（含 `packages/std/src/gateway/` 1,994L 纯字节协议编解码器迁移）→ `GW-6` CI 补跑 → `CB-3` + `CB-cold-copy`（独立性能波排查 `copy_bytes.rx --no-cache` 冷构建耗时回退）。
3. **当前状态**：`w546-stage3` 已就绪，继续在本手动 `/goal` 会话内顺推后续里程碑（不新开会话）。
