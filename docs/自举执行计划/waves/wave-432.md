# Wave 432 (`S6c-1`: 清零全仓剩余 `.store.rx` 夹具并修复 `.state.zx` 检查路径)

**结论**：完成 `S6c-1`——迁移并物理删除 `packages/test` 最后 `3` 个 `.store.rx` 夹具及库/导入路径/所有权/规则单测（仓内 `.store.rx` 实存数降至 `0`），并修复 `zxc check-rx --entry` 的 `.state.zx` 分流与悬空软链接 `FileNotFound` 诊断。

- **Stage1 & Verify**：`w432-stage1`（`-Doptimize=ReleaseSmall`）`bin=12.80 MB` (`13,423,424 B <= 13,631,488 B`)，`Segment __TEXT=13,214,455 B < 13,418,496 B`；`verify_tier1.py` `12/12 PASS`（`107.4s`，含 `smoke_stage1.py` `wall=9.35s max_rss=335MB`、`CLI store_paths_test` `16/16` 与 `CLI watch_test`）；`test-rx-store-paths` `16/16`、`test-rx-attribute-runtime` `6+55`、`test-rx-inference` / `test-library-link` / `test-library-codec` / `test-ownership-contracts` 全通、`test-zx-import-paths` `14/14`、`test-state-runtime` `33/33`、`format:check` `exit=0`、`test:rules` `44/44`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## 核心改动

1. **清零仓内 `.store.rx` 夹具（`rx/attributes/runtime`、`rx/inference/{parallel,store}` 删除 `3` 个 `.store.rx`）**：将属性运行时、`Parallel` 推断与 `Store` 推断夹具改为 `.state.zx` / `<State>` / `$state` / `useState`（仅余纯 `setter` 与 `{ $store }` 语法测试以内联字面量暂留待 `S6c-2` 一并拆除）。
2. **库/导入/所有权/路径与仓规测试迁移（`library/`、`modules/import_paths/`、`ownership/`、`store_paths_test.ts`、`test_repo_rules.py`）**：全面迁移至 `.state.zx` 与 `state_definitions` 并保持 16 项物理路径/软链接越界与所有权契约零放宽。
3. **修复 `check-rx` 状态图注册与悬空链接检查（`packages/cli/src/cli/rx/{load.zig,collection/}`）**：`load.zig` 将 `.state.zx`/`.listener.zx` 拆入 `app_states` 注册到依赖图，将 `unavailable.rx` 转为 `unavailable.zx` 拦截悬空 `.state.zx` 软链接并准确输出 `FileNotFound`。

- **Diff**：`PROD_ZIG +34 -3 NET=+31 (SEED_NET=+0)`，`EFF_RX_ZX +18 (eff +20/-2, raw +111/-56 net +55, new_files=4, deleted_rx=4)`。
