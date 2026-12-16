# Wave 464: EU-2a 试点 — CLI 多模块入口裁剪与常量 / 监听导出聚合（`150 → 100`）

**结论**：完成 `EU-2a` 小范围试点，在不制造 `<Switch>` 空壳或 ABI 膨胀的前提下将 [source.json](../../../packages/cli/build/source.json) 从 `150` 个碎片入口压降至 `100` 个（`-33.3%`）：清理 `32` 个零 Zig 调用方的冗余入口，合并 `10` 组常量为 `cli_constants`（`-9`），试点多导出 `.zx` 聚合桶 `watch_exports` 收编 `10` 个监听/观测/后端辅助入口（`-9`）。实测 CLI 编译耗时 `46.59s`，二进制体积与基线完全持平（`18,989,344 B` / `+0 B`），`12` 组核心测试套件与 `49/49` 规则测试全部通过。

- **Build**: 沿用固定 `w454-stage3`，`packages/cli` 使用 `-Doptimize=ReleaseSmall` `46.59s` 编译通过，`zxc` 体积 `18,989,344 B`（零回退），`REPO_RULES=PASS`（`unref=0`），`AUDIT=PASS`
- **Verify**: `test-backend-publish`、`test-watch-headers`、`test-watch-recovery`、`test-generation-runtime`、`test-build-modes`、`test-rx-cli`、`test-rx-watch`、`test-package-manifest`、`test-package-install`、`test-library-publish`、`test-semantic-lint`、`test-standard-cli` 与 `pnpm run test:rules`（49/49）全绿

## 核心改动

- **清理无 Zig 调用冗余入口（`packages/cli/build/source.json`）**：核实并移除 `32` 个仅在 `.rx`/`.zx` 内部被导入、没有任何 Zig 宿主引用（`@import("cli_source").*`）的内部入口；新增 `facade/` 根映射并将 `source.zig` 接入 `src/cli/facade`。
- **常量合并与多导出 `.zx` 试点（`packages/cli/src/cli/facade/{constants,watch_exports}.zx`）**：`cli_constants` 按 [bootstrap_constants.zx](../../../packages/compiler/src/zx/modules/bootstrap_constants.zx) 规范汇集 `10` 份静态常量定义并更新 `9` 处 Zig 调用点；`watch_exports` 按 [exports.zx](../../../packages/genz/src/analysis/facade/exports.zx) 规范用直接再导出收敛 `10` 个 `.zx` 辅助函数并更新 `7` 处 Zig 调用点，保留 `run.State` 等 `.rx` 入口不变。
- **Diff**: 18 modified + 3 new files（2 facades + `wave-464.md`），生产 Zig `-1` 行（`+60/-61`），`unref=0`，零新增注释或 `--serve` / worktree 残留。
