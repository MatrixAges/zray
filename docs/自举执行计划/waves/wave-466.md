# Wave 466: EU-2c — 无状态 `.rx` 门面收敛、零包别名与 `source.zig` 精简（收口 `EU-2`）

**结论**：完成 `EU-2c` 并正式收口 `[x] EU-2`：在 [source.json](../../../packages/cli/build/source.json) 合并 `5` 组正交无状态 `.rx` 门面（`lint_io_ops` 4->1、`toolchain_ops` 3->1、`compilation_io_ops` 2->1、`rx_check_ops` 2->1、`scopes_ops` 2->1，`60 -> 52` 入口，较 `EU-2` 起点 `150` 累计精简 `65.3%`），补齐 `watch/driver/index.zx` 与 `watch/observation/index.zx` 移除全部 `7` 条临时 `"packages"` 映射（`10 -> 3`），并以循环表精简 [source.zig](../../../packages/cli/build/source.zig) 拷贝样板；另修复 `native_backend.rx` 工具链缓存诊断前缀回归。`cli` 构建 `43.15s`（初试点 `46.59s`）、体积 `18,990,192 B`（相对 `18,989,344 B` 仅 `+848 B`），`15` 组测试套件与 `49/49` 规则测试全部通过。

- **Build**: 沿用固定 `w454-stage3`，`packages/cli` `-Doptimize=ReleaseSmall` `43.15s` 编译通过，`zxc` 体积 `18,990,192 B`，`REPO_RULES=PASS`（`unref=0`），`AUDIT=PASS`
- **Verify**: `test-semantic-lint`、`test-standard-cli`、`test-rx-cli`、`test-rx-watch`、`test-build-modes`、`test-generation-runtime`、`test-backend-publish`、`test-package-manifest`、`test-package-install`、`test-library-publish`、`test-watch-headers`、`test-watch-recovery`、`test-state-runtime`（33/33）、`test-loop-string-copy`、`test-toolchain`（8/8）与 `pnpm run test:rules`（49/49）全绿

## 核心改动

- **正交无状态 `.rx` 门面与调用迁移（`packages/cli/src/cli/facade/{lint_io,toolchain,compilation_io,rx_check,scopes}_ops*`, `packages/cli/src/**`）**：复用 `zx.facade.Operation` 与显式 `<Switch>` 分发，`source.json` 终局保留 `46` `.rx` + `6` `.zx` 桶共 `52` 个入口。
- **消除临时 `"packages"` 别名与精简 `source.zig`（`watch/driver/index.zx`, `watch/observation/index.zx`, `facade/{watch_exports,constants}.zx`, `build/{source.zig,source.json}`, `native_backend.rx`）**：移除 `driver/*`、`observation/*` 临时别名并对齐 `zxc toolchain cache: <err>` 诊断输出。
- **Diff**: 20 changed（19 modified + 1 rotated monitor HTML removed）+ 13 new files（5 `.rx` + 5 `*_model.zx` + `driver/index.zx` + `wave-466.md` + 1 rotated monitor HTML），`unref=0`，零 `--serve` 或 worktree 残留。
