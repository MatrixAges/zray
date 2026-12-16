# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-484.md](waves/wave-484.md)：`G2-3`（跨模块 `Cursor`、`yield ...sub` 委托与 RX 驱动）完成——打通导出 `Cursor<Y, R?, N?>`、`CursorStep<Y, R>` 结构化注解、静态展平 `const r = yield ...sub(args)`、与 `RX <Loop>` + `<Switch>` + `<State>` E2E；`STAGE1_SMOKE=PASS`（`wall=10.70s`、`max_rss=335MB`、`bin=12.92MB` / `13,547,488 B`，守住 `<= 13.00MB`）、`compiler test` `386/386`、`test-generators-cursor` `41/41`、`test-generators` `27/27`、`cli`、`zxc lint` 0 错、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **置顶最高优先级 — `G2` 收尾（剩余体积余量约 `82 KB`，先于剩余 `SH-1`..`SH-6`，见 [zx_generators_plan.md §4](../zx_generators_plan.md#4-part-g2拉取式与双向生成器cursory-r-n-置顶优先实施)）**：
    - 下一波立即启动 **`G2-4`（Tier 2 三阶段不动点晋升新 `stage0` + 冷态实测）**：执行 `stage1 == stage2 == stage3` 并验证体积 `<= 13.00 MB`、晋升新 `stage0`，同步补测 `calc.zx` 与自举全冷 `zray -> bin` 耗时与峰值 RSS。
    - 随后完成 `G2-5`（Lint 启用 `prefer-cursor-step`/`prefer-cursor-machine`、试点迁移与文档同步）。
2. **暂后置队列（待 `G2-4..G2-5` 完成后恢复）**：`SH-1`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
