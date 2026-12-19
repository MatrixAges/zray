# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w529-stage3/bin/zxc-bootstrap` (`12.48 MB`, `13,090,896 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `f4729e55493b63a1088e98b888321017925887aef2caa74f885e0572bb15329c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-529.md](waves/wave-529.md)：对照 [plan-529.md](plans/plan-529.md) 物理删除 `packages/std/interfaces/path.d.zx` 与全部 7 个 `packages/std/src/path/**/*.zig`（`-2,723L`），迁移 `test-standard-path` 至纯 ZX 测试桥（保留全部断言与 OOM 检查），并完成 **`w529-stage2 == w529-stage3` 逐字节不动点**晋升新 `stage0`（`12.48 MB`）；3 轮隔离冒烟 `10.12–10.17s / 355–356MB`，`compiler`/`pkgs`/`cli`、`test-standard-path`、`test-standard-runtime`、`test-zlib`、`test-toolchain`（8/8）、`test-library-publish` 与 `unref=0` 全绿。

## Next Queue

1. **新建 `plan-530.md` 推进下一批大步自举迁移（`--wave-gate`，`>= 3,000` 行生产 `.rx`/`.zx`）**：依托 `w529-stage3`（`std:path`/`std:zlib`/`std:url`/`std:json`/`std:compress`/`std:regex` 全为纯 ZX），并行推进剩余 `FS-1` 纯值 `std` 模块（`std:encoding`、`std:integer`、`std:float`、`std:math`、`std:bytes` 非 SIMD）与 `compiler/src/` 剩余非薄壳文件（`rx/analysis/{project,app_state}.zig`、`zx/modules/{project,unreferenced,artifact,link/source}.zig`）摸底/迁移。
