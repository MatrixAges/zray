# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-runner` 先写 `/tmp` 提示词单行派发、禁止轮询）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-478.md](waves/wave-478.md)：迁出 `cli/lint/{policy,barrel}.zig`（`1,025L`）至 `packages/lint/src/policy/` 与 `packages/cli/src/cli/lint/policy/` 纯 RX/ZX 并物理删除两文件——`PROD_ZIG_NET=-938`（`DEL_FILES=2`, `MAX_SINGLE=+50`, `SEED_NET=0`）；`test-semantic-lint` 10/10、`verify_tier1` 12/12（`345.4s`，烟测 `wall=10.21s` / `max_rss=334MB` / `bin=12.83MB`）、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **`SH-1`（轻型包自举清零：`packages/dsl` 残留清理 + `compiler/src/rx/syntax_adapter/root.zig` + `packages/pkgs/src/root.zig` + `packages/lint/src/source.zig`）**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 推进纯逻辑 `.zig` 物理清零（兼及 `SH-2.1` `genz` / `SH-3.1` `compiler/zx/ir/compare`），保持 `--wave-gate`（`PROD_ZIG_NET <= -150`、`DELETED_PROD_ZIG >= 2`、`POW=PASS`）。
2. **后续主线**：`SH-1`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
