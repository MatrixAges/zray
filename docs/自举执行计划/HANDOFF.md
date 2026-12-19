# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w527-stage3/bin/zxc-bootstrap` (`12.45 MB`, `13,057,904 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `51e3ee27d7b9099913aac1fd5092e2705067bad93e49a2433f27dbdf215fd90b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（默认经内置 `invoke_subagent` 2–3 路严格互斥 `--owns` 并发推进，未显式 `/swarm` 不调 `swarm`；所有诊断/调试命令强制 `run_bounded.py --timeout` 双重超时）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按里程碑提交原则。

## Latest Completed Wave

- [wave-528.md](waves/wave-528.md)：对照 [plan-528.md](plans/plan-528.md) 完成纯 ZX `std:zlib`（含 RFC 8878 Zstd，物理删除 8 个 `.zig` + `zlib.d.zx`）、纯 ZX 平台无关 `std:path`（23 文件 / 2,263 行，已切 `kind: "source"` 并纳入 `bootstrap_modules`）、CLI `-2 pub fn commit(` / `-2 .state.zx`（`library_public_proof` + `toolchain_locked_cache`）与 `genz` `body.zig` 纯事务/分发分析吸收（`-93L`）；全量定向回归（含 `test-zlib`、`test-standard-resources`、`test-standard-runtime`、`test-state-runtime` 33/33、`test-toolchain` 8/8、`test-library-publish`）与 `unref=0` 全绿，隔离冒烟 `wall=11.27s max_rss=356MB bin=12.47MB STAGE1_SMOKE=PASS`。

## Next Queue

1. **升级 `stage0` 并删除 7 个 `packages/std/src/path/*.zig`（`-2,723L`）**：以当前含纯 ZX `std:path` 的 `bootstrap` 产物晋升新 `stage0`，物理删除 `packages/std/src/path/**/*.zig` 与 `interfaces/path.d.zx`，清理 `std/src/root.zig`、`standard_types.zig`、`cli/build/standard.zig` 的 Zig `path` 绑定，将 `test-standard-path` 切至 `path_zx_impl.zig`。
2. **并行推进下一批 `FS-1` / `SH` 目标**：`std:encoding`、`std:integer`、`std:float`、`std:math`、`std:bytes`（非 SIMD）纯 ZX 化，以及 `compiler/src/` 剩余非薄壳文件（`rx/analysis/{project,app_state}.zig`、`zx/modules/{project,unreferenced,artifact,link/source}.zig`）摸底迁移。
