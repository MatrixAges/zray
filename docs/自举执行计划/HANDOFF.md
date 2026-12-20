# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w542-stage3/bin/zxc-bootstrap` (`12.85 MB`, `13,471,824 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `c7946db0976e1638c145b8a3e0e456ef6d596acaf9de12a4071962e31d2b9872`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-542.md](waves/wave-542.md)：完成 `DX-7`（修复 `core/src/root.zig` `errorEffects` 借用参数解引用恢复 `test-zx-cancel-analysis` 全绿；引入 `ast.Type.capability`/`NodeKind.Capability`；收敛三份重复 `#__zx_cap_` 校验至共享纯 ZX `source_capabilities/{model,resolve,step_capability}.zx` 与薄适配器 `source_capabilities.zig`，净减 **209 行** Zig 且 `test-fs3a` 7/7 零泄漏；完成 `smoke_stage1.py` 冷首跑 `+1.21s` OS/AMFI 开销拆解与空闲 `copy_bytes.rx --no-cache` `18.26–18.97s` 实测；确认 `test-native-references-library` `ReleaseSafe` 复现 Zig 0.17.1 编译器 `SEGV`）。晋升三阶段逐字节不动点 `w542-stage3`（`12.85 MB`, 4/4 隔离冒烟 `11.21–11.57s / 418–421 MB`）；`unref=0`、`REPO_RULES=PASS`、`format.mjs --check`、`AUDIT=PASS`（`--diagnosis-gate`）全绿。

## Next Queue

1. **推进 `DX-6(2)` + `M1`（已确认，进入清理死代码 + 迁纯 ZX 网关编解码 + 补齐 `std:sys/*`）**：物理删除零新特性死代码（`packages/napi/src/{root,read,write,value}.zig`、`packages/core/src/utf8.zig`、`std:sys/compress`、`std:sys/crypto.sha256`），迁移 `declarations.zig`、`std:random`、`std:log` 与 `packages/std/src/gateway/` 纯字节协议编解码器，并补齐 `std:sys/{io,process,http}` 与 `request_context`/`os`/`blake3UpdateFile` 绑定（`--wave-gate` 需累积 `>= 3,000` 生产 `.rx`/`.zx` 新增行后提交）。
2. **随后按已确认顺序推进 `M6-1..5` → `M5-1..3` → `M2 (M2-a + M2-b)` → `M3 (先方案 B)` → `M4-轻` 以及 `FS-3b` / `FS-4` / `SH-Phase 0`–`SH-Phase 6` / `FS-5` / `GW-6` CI 补跑 / `CB-3`**。
3. **持续关注**：`copy_bytes.rx --no-cache` 冷构建已从历史 `13.84s`/`15.58s` 升至 `18.26–18.97s`（`530,432 B`），在合适时机单独开性能波排查并在 `CB-3` 根治。
