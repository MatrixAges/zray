# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-runner` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-480.md](waves/wave-480.md)：迁出 `unreferenced.zig` Collector JSON 读写至纯 ZX（`-135L`，零 `std:json`），将 `ref_init_imports.zig`（`-91L`）与 `local_ref_init.zig`（`-43L` + `local_states.zig` 纯度检查）迁入 RX/ZX 并物理删除后两文件——`PROD_ZIG_NET=-206`（`DEL_FILES=2`, `MAX_SINGLE=+40`, `SEED_NET=0`）；增量 `stage1` + `smoke_stage1`（`wall=11.57s` / `max_rss=333MB` / `bin=12.84MB`）、`compiler test`、`cli`（`19,095,264 B`）、`test-semantic-lint`/`test-state`/`test-state-runtime`（33/33 E2E）、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS POW=PASS`。

## Next Queue

1. **置顶最高优先级 — `G2` 拉取式与双向生成器 `Cursor<Y, R?, N?>`（先于剩余 `SH-1`..`SH-6`，见 [zx_generators_plan.md §4](../zx_generators_plan.md#4-part-g2拉取式与双向生成器cursory-r-n-置顶优先实施) 与 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)）**：
    - 下一波立即启动 **`G2-1`（单向 `Cursor<T>` 试点）**：扩展 ZX 表达式级 `yield` 与 `Cursor<T>` 解析，在 `analyzer/expressions/traversal/cursor/` 落地单模块私有无栈标签联合状态机降级与单所有权仿射校验，补齐 `packages/test/tests/generators/cursor/` 等价性 / `CountingAllocator` 零分配 / 反例套件；随后依次推进 `G2-2` → `G2-3` → `G2-4`（Tier 2 晋升 `stage0`）→ `G2-5`；全程严守 `zxc-bootstrap <= 13.00 MB`。
2. **暂后置队列（待 `G2-1..G2-5` 完成后恢复）**：`SH-1`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
