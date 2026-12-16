# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-runner` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-479.md](waves/wave-479.md)：迁出 `unreferenced.zig` 五组核心算法（`-319L`）与 `local_ref_sites.zig`（`-95L`）、`resolve_refs.zig`（`-70L`）至纯 RX/ZX 并物理删除后两文件——`PROD_ZIG_NET=-414`（`DEL_FILES=2`, `MAX_SINGLE=+35`, `SEED_NET=0`）；增量 `stage1` + `smoke_stage1`（`wall=9.83s` / `max_rss=335MB` / `bin=12.86MB`）、`compiler test`、`cli`（`19,059,536 B`）、`test-semantic-lint`/`test-state`/`test-state-runtime`（33/33 E2E）、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **`SH-1` / `SH-2.1` / `SH-3.1`（纯逻辑 `.zig` 物理清零与减负）**：继续推进 `packages/dsl`（或 `compiler/src/zx/ir/compare/function.zig` / `genz/src/zx/expression_map.zig` / `packages/pkgs/src/root.zig` / `compiler/src/rx/syntax_adapter/root.zig`），保持 `--wave-gate`（`PROD_ZIG_NET <= -150`、`DELETED_PROD_ZIG >= 2`、`POW=PASS`）。
2. **后续主线**：`SH-1`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
