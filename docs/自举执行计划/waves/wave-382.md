# Wave 382: 缓存清理与 W376–W379 纯 Zig 瘦身（state_hooks / prepare / ahead）

**结论**：清理 21.9 万+ 过期缓存条目并抽取 `state_hooks.zig`/`prepare.zig`/`ahead.zig` 公共辅助函数，净收回 `-175L` 手写 Zig（三文件均严格缩减），冒烟再微降至 `8.05–8.47s`。

- **Smoke**: `bin=12.74 MB`, `wall=8.47s`（Tier 1 复测 `8.05s`）, `max_rss=276MB`
- **Boot**: `boot_cold=113.33s / 1106.7 MiB`（`13,357,776 B`, 空缓存全冷 `bootstrap-stage`）
- **Verify**: `Tier 1 PASS`（12/12, `353.0s`），`zig ast-check` 全过

## 核心改动

- **过期构建缓存清理**：执行 `clean_build_artifacts.py --apply` 释放 `7.52 GiB`（移除 `packages/test`、`cli`、`compiler` 等 39 个缓存目录下 `219,000+` 条过期条目）。
- **合成编译与作用域映射瘦身（`state_hooks.zig` `-94L`）**：抽取共享 `compileSynthetic` 统一 `compileApplyModule` 与 `compileEntryContextWrapper` 的解析/分析/链接主干，收拢单一消费者映射包装。
- **Provider 构建与 Facade 错码收口（`prepare.zig` `-44L`、`ahead.zig` `-37L`）**：抽取 `appendProviderCall`、`collectProviderScope` 与 `Preparation.mapFacadeError` 消除重复构造与错误映射分支。
- **Diff**：`packages/` 共 3 个生产 `.zig` 文件净减 `-175L`（`+262 / -437`，`MAX_SINGLE=-37`）。
