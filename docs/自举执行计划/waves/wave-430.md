# Wave 430 (`S6a`: 迁移 `packages/pkgs` 与 `packages/cli` `.store.rx` 至 `.state.zx`)

**结论**：完成 `S6a`——删除 `packages/pkgs` 未使用 `.store.rx`（`1` 个）并将 `packages/cli` 全部 `29` 个 `.store.rx`、`$store` 与 `setter` 迁移为 `.state.zx`（`createState`）、`<State>` 与 `useState`，保持双语法窗口以兼容固定 `stage0`，并修复监听宿主状态生命周期使其复用并发请求句柄与代际释放。

- **Stage1 & Verify**：`w430-stage1`（`-Doptimize=ReleaseSmall`）`bin=12.80 MB` (`13,423,424 B <= 13,631,488 B`)，`Segment __TEXT=13,209,973 B < 13,418,496 B`；空闲 `smoke_stage1.py` `wall=9.27s max_rss=335MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；`cli build && cli test` 退出码 `0`、`test-state-runtime` `33/33`（含 `S0 watch mode`）、`test-state` PASS、`test-gateway` `90/90`、`test-rx-state-app` `8/8`、`test:rules` `44/44`；`verify_tier1.py` `12/12 PASS`（`244.0s`，含 `CLI watch_test`）、`format:check` `exit=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## 核心改动

1. **包管理清理（`packages/pkgs/src/install/archive/cache.store.rx`）**：确认仓内零引用后物理删除该遗留 `.store.rx` 文件，实现 `packages/pkgs` `.store.rx` 清零。
2. **CLI 全量状态迁移（`packages/cli/src/**`：`29` 个 `.state.zx`、`76` 个 `.rx`、`51` 个 `.zx`）**：将 `cache`/`library`/`lint`/`native_sources`/`project`/`rx`/`sources`/`toolchain`/`watch`/`package` 全部 `29` 个 `.store.rx` 替换为 `.state.zx`（单对象默认导出、多对象具名导出），补全可空字段 `?` 与强类型状态字面量，全量删尽 `packages/cli` `.store.rx` / `$store` / `setter`。
3. **监听宿主请求句柄与代际清理（`packages/cli/src/cli/watch.zig`）**：将直接传入 `run.State` 与手动回写指针的跨轮 arena 释放逻辑改造为 `stores.request()` 请求作用域与 `.Delay`/`.Release` 时 `req.deinit(); stores.releaseRetired(); req = stores.request();`，消除多轮监听重建中 `backend_paths` 悬垂引用。

- **Diff**：`PROD_ZIG +10 -19 NET=-9 (SEED_NET=+0)`，`EFF_RX_ZX +195 (eff +644/-449, raw +1171/-812 net +359, new_files=29, deleted_rx=30)`。
