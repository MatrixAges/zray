# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w467-stage3/bin/zxc-bootstrap` (`12.81 MB`, `13,431,536 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `41b742a1bf76815e6687c79a2c39b4e855455e251cf61c11c341a75d1f51e75c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-469.md](waves/wave-469.md)：完成 `EU-3c-1`（`packages/cli` 迁至标准 `pkg.yaml` 并清零最后 3 条包别名，14 处目录直连真实逻辑路径，`cli` 编译 `47.91s` / `18,990,192 B` `+0 B`，`EXPORTS_PARITY=PASS count=80`，11 组测试、`49/49` 规则测试与 `unref=0` 全绿）。

## Next Queue

1. **`EU-3c-2`（`packages/compiler` 4 分区清单迁至标准 `pkg.yaml`，收口 `EU-3`）**：替代 [entries.zig](../../packages/compiler/build/entries.zig) / [parser.zig](../../packages/compiler/build/parser.zig) 序列化生成的 4 份 JSON 清单（`main`/`execution`/`io`/`host`），保持分区编译、增量缓存与 `report_unreferenced` 等价，并通过三阶段不动点验证。
2. **后续主线**：`EU-4`（测试夹具迁移与退役 `--manifest <*.json>`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
