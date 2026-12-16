# Wave 465: EU-2b — CLI 余量 44 个单函数 `.zx` 入口全部收敛（`100 → 60`）

**结论**：完成 `EU-2b`：沿用经 `EU-2a` 验证的多导出 `.zx` 聚合桶模式，将 [source.json](../../../packages/cli/build/source.json) 剩余全部 `44` 个单函数 `.zx` 入口收敛进 `cli_exports`（12）、`compilation_exports`（16）、`rx_exports`（12）、`lint_exports`（4）`4` 个聚合出口（`100 -> 60` 入口，零零散单函数 `.zx` 入口残留），补齐 `6` 个子目录 `index.zx` 出口并清除全部 `barrel` lint 错误。实测 CLI 构建耗时降为 `43.82s`（前波 `46.59s`），体积 `18,989,392 B`（仅 `+48 B`），`14` 组测试套件、`zxc lint` 与 `49/49` 规则测试全部通过。

- **Build**: 沿用固定 `w454-stage3`，`packages/cli` `-Doptimize=ReleaseSmall` `43.82s` 编译通过，`zxc` 体积 `18,989,392 B`（`+48 B`），`zxc lint packages/cli/src/` 零报错，`REPO_RULES=PASS`（`unref=0`），`AUDIT=PASS`
- **Verify**: `test-backend-publish`、`test-semantic-lint`、`test-standard-cli`、`test-rx-cli`、`test-rx-watch`、`test-build-modes`、`test-generation-runtime`、`test-package-manifest`、`test-package-install`、`test-library-publish`、`test-watch-headers`、`test-watch-recovery`、`test-state-runtime`、`test-loop-policy` 与 `pnpm run test:rules`（49/49）全绿

## 核心改动

- **四组多导出 `.zx` 桶全量收编（`packages/cli/src/cli/facade/{cli,compilation,rx,lint}_exports.zx`, `packages/cli/build/source.json`）**：全部 `44` 个剩余 `.zx` 入口按子系统内聚归口并迁移 `20` 个 Zig 调用文件（`cli`/`test`），`entries` 从 `100` 压降至 `60`（`54` `.rx` + `6` `.zx` 桶）。
- **子目录 `index.zx` 对齐与零旁路（`compilation/index.zx`, `native_sources/bundle/index.zx`, `{compilation/cache,library/analysis,lint/semantic,rx/checking/{function,project},package/command}/index.zx`, `rx/checking/project/model.zx`）**：消除 `10` 处 `prefer-barrel-import`/`no-barrel-bypass` 并移除冗余 `"package/command/*"` 包映射。
- **Diff**: 28 modified + 11 new files（4 facade 桶 + 6 `index.zx` + `wave-465.md`），生产 Zig `+44`（`+132/-88`，最大单文件 `+9`），`unref=0`，零新增注释或 `--serve` / worktree 残留。
