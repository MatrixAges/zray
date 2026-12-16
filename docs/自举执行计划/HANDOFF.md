# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w471-stage3/bin/zxc-bootstrap` (`12.79 MB`, `13,414,912 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `a852d8a0f95433bcfe071ae4ed248f5c8dd4231dae10d66b095c843dae80b27c`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-runner` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-482.md](waves/wave-482.md)：前置编译器瘦身完成——拆分 CLI 专用 `lint_cli_facade` 并清除 `shared_generation.zig` 废弃 `reportLintCensus` 钩子、合并 `execution_genz_heavy_facade` 进 `execution_genz_facade`（`entries.zig=+0`）、移除 `LibrarySourceExports` 包装并将 `SourceAbi` 移入 `execution_compiler_facade`；`zxc-bootstrap` 从 `12.95MB`（`13,580,512 B`）降至 **`12.79MB`（`13,414,912 B`，`-165,600 B`）**，`PREFER_GEN_HITS=0`、`STAGE1_SMOKE=PASS`（`wall=11.54s` / `max_rss=336MB`）、`compiler test`、`cli`、6 组定向 E2E（含 `test-semantic-lint`/`test-zx-parallel-runtime`/`test-verification-resources`/`test-generators-cursor`/`test-generators`）、`test:rules` 49/49、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **置顶最高优先级 — `G2` 拉取式与双向生成器 `Cursor<Y, R?, N?>`（已重获 ~215 KB 体积余量，先于剩余 `SH-1`..`SH-6`，见 [zx_generators_plan.md §4](../zx_generators_plan.md#4-part-g2拉取式与双向生成器cursory-r-n-置顶优先实施)）**：
    - 下一波立即启动 **`G2-2`（双向 `Cursor<Y, R, N>` 核心）**：支持 `Cursor<Y, R>` 与 `Cursor<Y, R, N>`、合成 `$CursorStep`（`Yielded: Y | Done: R`）、`start()` / `next(reply)`、表达式级 `const v = yield req`、分支与嵌套 `loop` 跨 `yield` 存活变量打包、`try` 错误集透传及 Effect-TS 风格 Mock 解释器端到端测试；随后依次推进 `G2-3` → `G2-4`（Tier 2 晋升 `stage0`）→ `G2-5`；全程严守 `zxc-bootstrap <= 13.00 MB`。
2. **暂后置队列（待 `G2-1..G2-5` 完成后恢复）**：`SH-1`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
