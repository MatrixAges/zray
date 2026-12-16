# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-runner` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-481.md](waves/wave-481.md)：完成 **`G2-1`（单向 `Cursor<T>` 试点）**——新增表达式级 `yield`/`Cursor<T>` 解析、通用 `isStructuralUnion` 识别、`analyzer/expressions/traversal/cursor/` 单模块私有无栈标签联合状态机降级与 `$Cursor#` 线性所有权校验，以及 `test-generators-cursor`（14/14 含 `FailingAllocator` 零分配验证）与 `test-generators`（27/27）；`PROD_ZIG=+4`（仅 AST 枚举）、`EFF_RX_ZX=+194`、`STAGE1_SMOKE=PASS`（`wall=10.57s` / `max_rss=331MB` / `bin=12.95MB`）、`compiler test`、`cli`、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **置顶最高优先级 — `G2` 拉取式与双向生成器 `Cursor<Y, R?, N?>`（先于剩余 `SH-1`..`SH-6`，见 [zx_generators_plan.md §4](../zx_generators_plan.md#4-part-g2拉取式与双向生成器cursory-r-n-置顶优先实施) 与 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)）**：
    - 下一波立即启动 **`G2-2`（双向 `Cursor<Y, R, N>` 核心）**：支持 `Cursor<Y, R>` 与 `Cursor<Y, R, N>`、合成 `$CursorStep`（`Yielded: Y | Done: R`）、`start()` / `next(reply)`、表达式级 `const v = yield req`、分支与嵌套 `loop` 跨 `yield` 存活变量打包、`try` 错误集透传及 Effect-TS 风格 Mock 解释器端到端测试；随后依次推进 `G2-3` → `G2-4`（Tier 2 晋升 `stage0`）→ `G2-5`；全程严守 `zxc-bootstrap <= 13.00 MB`。
2. **暂后置队列（待 `G2-1..G2-5` 完成后恢复）**：`SH-1`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
