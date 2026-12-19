# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w529-stage3/bin/zxc-bootstrap` (`12.48 MB`, `13,090,896 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `f4729e55493b63a1088e98b888321017925887aef2caa74f885e0572bb15329c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-530.md](waves/wave-530.md)：对照 [plan-530.md](plans/plan-530.md) 三轨并发完成纯 ZX `std:math`（21 文件 / `1,495L`，全部 `error{ }!`）与纯 ZX `std:crypto`（73 文件 / `5,337L`，含 SHA-256/512、HMAC/HKDF/PBKDF2、Scrypt、AES-128/256-GCM、ChaCha20-Poly1305），物理退场 `math.zig` + `math.d.zx`，切换 `std:math`/`std:crypto` 为 `kind: "source"` 并把 `std:crypto` 纳入 `bootstrap_modules`；`compiler`/`pkgs`/`cli`、`test-standard-resources`、`test-standard-runtime`（10 组 `crypto` JSONL）、`test-toolchain`/`test-library-publish`/`test-ergonomics`、`unref=0`、`REPO_RULES=PASS` 与隔离冒烟（`10.10s / 356MB / 12.48MB`）全绿。

## Next Queue

1. **新建 `plan-531.md`（`--diagnosis-gate`）**：基于 `w529-stage3` 快照 `w531-stage1`，物理删除旧 Zig `packages/std/interfaces/crypto.d.zx` 与 `packages/std/src/crypto/{root,hash,kdf,aead,scrypt,compare}.zig`（保留 `blake3.zig`、`random.zig`、`sha256.zig` 供 Effect Module/`gateway`），清理 `std/src/root.zig`、`standard_types.zig`、`cli/build/standard.zig` 中旧 `crypto` 绑定，完成 **`w531-stage2 == w531-stage3` 三阶段不动点晋升**新 `stage0` 并跑 3 轮隔离冒烟与回归。
