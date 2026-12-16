# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w470-stage3/bin/zxc-bootstrap` (`12.81 MB`, `13,431,536 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `3c1554529180dc7f2597daf3a1b6ac3899e2bc94ddfbe0a704d4d76c6ab147d9`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-470.md](waves/wave-470.md)：完成 `EU-3c-2` 并正式收口 `[x] EU-3`（编译器四分区清单全部迁至标准 `pkg.yaml` 并清退 `source_packages.zig` 11 条别名，冷三阶段自编译 `stage2 == stage3` 逐字节一致，晋升 `w470-stage3` 为新 `stage0`，`verify_tier1` `12/12`、`test:rules` `49/49`、`REPO_RULES=PASS` `unref=0`）。

## Next Queue

1. **`EU-4`（迁移 `packages/test` 临时 JSON 夹具并退役 `zxc-bootstrap --manifest <*.json>`，收口 `EU-1..4`）**：迁移 `packages/test/build/{parser_programs,function_effects,loan_report,types_sharding}.zig` 及其 `*.ts` 生成器为标准 `pkg.yaml`（`exports`），移除 `compat_main.json` 与 `manifest_loader`/`report_unreferenced`/`bind_interfaces`/`resident/const.zx` 中 `--manifest <*.json>` 私有 JSON 分支，跑通三阶段不动点与回归验收。
2. **后续主线**：`SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
