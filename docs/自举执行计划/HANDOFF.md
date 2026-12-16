# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-483.md](waves/wave-483.md)：`G2-2`（双向 `Cursor<Y, R, N>` 核心）完成——打通 `Cursor<Y, R>` / `Cursor<Y, R, N>`、`$CursorStep`（`Yielded`/`Done`，支持裸与 `Cursor.*` 模式匹配）、`start()` / `next(reply)` 四函数状态机降级、表达式级 `const v = yield req` 切分、分支与嵌套 `loop` 存活变量打包、`try` 错误透传；`STAGE1_SMOKE=PASS`（`wall=10.61s`、`max_rss=336MB`、`bin=12.87MB` / `13,497,840 B`，`+82,928 B` 严守 `<= 13.00MB`）、`compiler test` `386/386`、`test-generators-cursor` `29/29`（含零分配 Effect-TS Mock 解释器）、`test-generators` `27/27`、`cli`、全量 `.zx`/`.rx` `zxc lint`、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **置顶最高优先级 — `G2` 拉取式与双向生成器 `Cursor<Y, R?, N?>`（剩余体积余量约 `132 KB`，先于剩余 `SH-1`..`SH-6`，见 [zx_generators_plan.md §4](../zx_generators_plan.md#4-part-g2拉取式与双向生成器cursory-r-n-置顶优先实施)）**：
    - 下一波立即启动 **`G2-3`（跨模块、子流程委托与 RX 驱动）**：打通跨模块导出 `Cursor`（含 RX 混合工程）、带返回值 `const r = yield ...sub(args)` 静态展平内联，以及 RX `<Loop>` + `<Switch>` 驱动 `Cursor` 对接真实能力 / `State` 的端到端测试；随后推进 `G2-4`（Tier 2 晋升新 `stage0` + 冷态实测）→ `G2-5`（Lint 启用 + 试点迁移 + 文档同步）；全程严守 `zxc-bootstrap <= 13.00 MB`。
2. **暂后置队列（待 `G2-1..G2-5` 完成后恢复）**：`SH-1`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
