# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w541-stage3/bin/zxc-bootstrap` (`12.85 MB`, `13,471,808 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `d8f6268fb2de735e8a7df186ad76bf57cad50925a65a0636a0830944af1446f5`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-541.md](waves/wave-541.md)：完成 `DX-1` 全清（22 个编译器文件 41 处 `"Store"` → `"State"`）、`DX-4`（`MissingCapacity`、必空 `[]` `is_empty_list.zx` 拦截 + 保留 `std:{csv,json,zlib}` MUST 格惰性初始化缓冲兼容 + `test-dx46`）、`DX-5`（`test-doc-examples` 防漂移回归 + 5 处文档修正）与 `DX-6(1)`（8 个 `genz` 分析文件显式处理 `Atomic`/`AlignedSlice`/`PageRegion`）。晋升三阶段逐字节不动点 `w541-stage3`（`12.85 MB`, 稳态 3/3 隔离冒烟 `11.16–11.19s / 419–420 MB`）；全量回归（含 `test-standard-resources` `zlib`/`json`/`csv` 全绿）、`unref=0`、`REPO_RULES=PASS`、`format.mjs --check`、`AUDIT=PASS`（`--diagnosis-gate`, `PROD_ZIG=+0`）全绿。

## Next Queue

1. **优先处理 `DX-7`（依据 `docs/behavior_health_diagnosis.md` `2026-12-20 04:22` 纠偏指令，`--diagnosis-gate`）**：用 `zx.facade.DerefOne` 修复 `packages/core/src/root.zig`（`errorEffects`）恢复 `test-zx-cancel-analysis` 编译通过并核查 `test-native-references-library` `ReleaseSafe` `SEGV`；收敛 `source_signature.zig`/`execution/body.zig`/`mixed/zx.zig` 三份重复 `#__zx_cap_` 桥接及 `parse.zig` 空枚举编码；空闲隔离复测全冷 `copy_bytes.rx --no-cache` 与 `smoke_stage1.py` 首跑冷抖动来源。
2. **随后推进 `DX-6(2)` + `M1`（已确认）**：清理零新特性死代码（`packages/napi/src/{root,read,write,value}.zig`、`packages/core/src/utf8.zig`、`std:sys/compress`、`std:sys/crypto.sha256`），迁移 `declarations.zig`、`std:random`、`std:log` 与 `packages/std/src/gateway/` 纯字节协议编解码器，并补齐 `std:sys/{io,process,http}` 与 `request_context`/`os`/`blake3UpdateFile` 绑定。
3. **随后按已确认顺序推进 `M6-1..5` → `M5-1..3` → `M2 (M2-a + M2-b)` → `M3 (先方案 B)` → `M4-轻` 以及 `FS-3b` / `FS-4` / `SH-Phase 0`–`SH-Phase 6` / `FS-5` / `GW-6` CI 补跑 / `CB-3`**。
