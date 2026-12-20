# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w543-stage3/bin/zxc-bootstrap` (`12.85 MB`, `13,471,792 B`, `-Dgenerated-partitions=4` 默认; 13 MB 硬限已取消，仅记录)
- **SHA-256**: `b3ee07c7440ce82a50b65363896594a925f685ff2d4302877ed7b4261d756e4a`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` + `NotificationTimeoutSeconds` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-543.md](waves/wave-543.md)：完成 `DX-8`（补强私有函数保留参数/函数名诊断并拆分 `privates/check_name.zx` 使 `resolve.zx` 356L ≤ 360L，在 `lint/syntax/style/header.zx` 补齐前置检查；`capability_enum_member` 改为不可输入哨兵 `"#capability"`、对齐 native `capability` 解析、统一复用 `is_capability.zx` 并同步修复两处硬编码残留 `ref_init_imports/resolve.zx` 与 `local_ref_init/type_check.zx`；新增 `in` 参数与 `FakeCap { capability }` 反例测试）。晋升三阶段逐字节不动点 `w543-stage3`（`12.85 MB`, `-32 B`, 4/4 隔离冒烟 `11.18–11.62s / 418–420 MB`）；Batch A/B、`unref=0`、`REPO_RULES=PASS`、`format.mjs --check`、`AUDIT=PASS`（`--diagnosis-gate`）全绿。

## Next Queue

1. **推进 `DX-6(2)` + `M1`（`DX-1..5, 7, 8` 已全部 `[x]`，进入清理死代码 + 迁纯 ZX 网关编解码 + 补齐 `std:sys/*`）**：物理删除零新特性死代码（`packages/napi/src/{root,read,write,value}.zig`、`packages/core/src/utf8.zig`、`std:sys/compress`、`std:sys/crypto.sha256`），迁移 `declarations.zig`、`std:random`、`std:log` 与 `packages/std/src/gateway/` 纯字节协议编解码器，并补齐 `std:sys/{io,process,http}` 与 `request_context`/`os`/`blake3UpdateFile` 绑定（`--wave-gate` 需累积 `>= 3,000` 生产 `.rx`/`.zx` 新增行后提交）。
2. **随后按已确认顺序推进 `M6-1..5` → `M5-1..3` → `M2 (M2-a + M2-b)` → `M3 (先方案 B)` → `M4-轻` 以及 `FS-3b` / `FS-4` / `SH-Phase 0`–`SH-Phase 6` / `FS-5` / `GW-6` CI 补跑 / `CB-3`**。
3. **持续关注**：`copy_bytes.rx --no-cache` 冷构建已从历史 `13.84s`/`15.58s` 升至 `18.26–18.97s`（`530,432 B`），在合适时机单独开性能波排查并在 `CB-3` 根治。
