# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w545-stage3/bin/zxc-bootstrap` (`12.97 MB`, `13,603,904 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `a773827120c68f704355f9e288c95e788599168440e01bd3b6631a9cbdd5a1ee`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有构建/测试/冒烟命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与 `--wave-gate` `>= 3,000` 生产 `.rx`/`.zx` 新增行按里程碑提交原则。

## Latest Completed Wave

- [wave-545.md](waves/wave-545.md)：合并完成 `DX-9`（多包/自举 `ownership-conflict` 物理源码路径定位、空源码字节偏移兜底、`ConflictReason.ReadonlyConstant` 与解构 `BorrowedInput`、嵌套 ABI 切片 `copy` 修复与 11 处标量 `empty_*.concat` → `copy(x)`）与 `DX-10`（无标签结构摘要与跨模块/跨库名义来源区分、`compiled/identity/unscope.zx`、跨模块同名用户能力消歧、`std:bytes.lastIndexOfSlice`/`lastIndexOfText` 与 `core/store_table/slot_kind.zx` 统一分类）。晋升三阶段逐字节不动点 `w545-stage3`（`12.97 MB`，隔离冒烟 `11.22s / 425 MB`）；19 组定向与核心回归、`unref_repo=0f/0e`、`format.mjs --check`、`REPO_RULES=PASS`、`AUDIT=PASS`（`--diagnosis-gate`）全绿。

## Next Queue

1. **`M6` 高频迁移人体工学语言特性里程碑（`M6-1..5` 合并一次验证提交，勿拆小碎步）**：`M6-1`（`loop`/`walk` 表达式级 `Throw`/`noreturn`）、`M6-2`（0 参数私有纯函数，去 `parse_one.zx`/`resolve.zx` `c_extern` 限制）、`M6-3`（双词法器含 SIMD `compaction` 支持 `\xNN`/`\0`/`0b`/`0o` 与 `InvalidUtf8` 保护）、`M6-4`（整数 `.toF32`/`.tryU64`/`.tryI32`/`.tryI64`/`.truncU8/16/32` 与浮点转整数）、`M6-5`（`u8[] == u8[]` / `!=` 直连 `zx.mem.eql`）。
2. **随后按既定顺序推进**：`M5-1..3` → `M2（M2-a + M2-b，并收尾 FS-4 轨 1 的 core/src/parallel.zig）` → `M3（先方案 B）` → `M4-轻` → `SH-Phase 0`–`SH-Phase 6` → `FS-5`（含 `packages/std/src/gateway/` 1,994L 纯字节协议编解码器迁移）→ `GW-6` CI 补跑 → `CB-3` + `CB-cold-copy`（独立性能波排查 `copy_bytes.rx --no-cache` 冷构建耗时 `18.26–18.97s` 回退）。
3. **当前状态**：`w545-stage3` 已就绪，继续在本手动 `/goal` 会话内顺推后续里程碑（不新开会话）。
