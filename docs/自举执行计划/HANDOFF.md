# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w531-stage3/bin/zxc-bootstrap` (`12.50 MB`, `13,107,376 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `0c7b47aa0a6e6f5aca29289cc4c85563990eb026a90400bef02915843c7cd54f`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-531.md](waves/wave-531.md)：对照 [plan-531.md](plans/plan-531.md) 物理删除 `packages/std/interfaces/crypto.d.zx` 与 5 个 `packages/std/src/crypto/{aead,compare,hash,kdf,scrypt}.zig`，裁剪 `std/src/crypto/root.zig` 与 `standard_types.zig` 旧 `crypto` 绑定，补充 `cli/build/standard.zig` `simd` 转发，将 `allocation_test.zig` 切至 `crypto_zx`，并完成 **`w531-stage2 == w531-stage3` 逐字节不动点**晋升新 `stage0`（`12.50 MB`）；3 轮隔离冒烟 `10.39–11.47s / 393–394MB`，`compiler`/`pkgs`/`cli`、`test-standard-resources`、`test-standard-runtime`、`test-toolchain`（8/8）、`test-library-publish` 与 `unref=0`（`reachable=13540/13359`）全绿。

## Next Queue

1. **新建 `plan-532.md` 推进下一批大步自举迁移（`--wave-gate`，`>= 3,000` 行生产 `.rx`/`.zx`）**：依托 `w531-stage3`（`std:path`/`std:zlib`/`std:url`/`std:json`/`std:compress`/`std:regex`/`std:math`/`std:crypto` 全为纯 ZX），并行推进剩余 `FS-1` 纯值 `std` 模块（`std:encoding`/`std:integer`/`std:float`/`std:bytes`/`std:string` 摸底与可迁子集）及 `SH-1`（`packages/dsl` + `compiler/src/rx/syntax_adapter`）、`compiler/src/` 剩余非薄壳文件。
