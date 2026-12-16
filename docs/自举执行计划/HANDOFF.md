# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w467-stage3/bin/zxc-bootstrap` (`12.81 MB`, `13,431,536 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `41b742a1bf76815e6687c79a2c39b4e855455e251cf61c11c341a75d1f51e75c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 子代理派发）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-467.md](waves/wave-467.md)：完成 `EU-3a`（为 `zxc-bootstrap` 与 `--report-unreferenced` 接入零依赖标准 `pkg.yaml` 加载器并过滤缓存目录，清理 `cli` 遗留 19 项未引用死代码，冷三阶段自编译 `stage2 == stage3` 逐字节一致，晋升 `w467-stage3` 为新 `stage0`，`verify_tier1` `12/12`、`test:rules` `49/49`、`REPO_RULES=PASS` `unref=0`）。

## Next Queue

1. **`EU-3b`（`packages/pkgs` 首批试点迁至标准 `pkg.yaml`）**：基于新 `stage0` (`w467-stage3`)，以标准 `pkg.yaml`（`exports` + `native_interfaces`）替代 [packages/pkgs/build/source.json](../../packages/pkgs/build/source.json)，验证构建耗时、RSS 与输出符号一致并全仓 `unref == 0`。
2. **后续扩面**：`EU-3c`（`packages/cli` 与 `packages/compiler` 4 分区清单迁至标准 `pkg.yaml`）→ `EU-4`（测试夹具迁移与退役 `--manifest <*.json>`）→ `SH-0`..`SH-6` → `FS-1`..`FS-5` → `CB-3`。
