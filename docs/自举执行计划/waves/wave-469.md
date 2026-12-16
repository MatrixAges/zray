# Wave 469: EU-3c-1 — `packages/cli` 迁至标准 `pkg.yaml` 与最后 3 项包别名清零

**结论**：将 [packages/cli/build/source.json](../../../packages/cli/build/source.json)（`52` 入口、`43` roots、`3` 条临时包别名、`23` 个原生接口）全面迁至标准公开格式 [pkg.yaml](../../../packages/cli/build/pkg.yaml)（零私有字段并通过 `zxc lint`），同步将 [source.zig](../../../packages/cli/build/source.zig) 中 14 个子目录直接暂存至真实逻辑路径并彻底清除最后 3 项 `"packages"` 兼容别名；`zxc` 体积零增长且 `80` 个导出符号顺序完全一致。

- **Build / Parity**：`packages/cli` 编译 `47.91s` / 体积 `18,990,192 B`（`+0 B`）；冷生成 `1.54s`、`137.47 MB` RSS（迁移前 `1.55s` / `132.66 MB`），`EXPORTS_PARITY=PASS count=80`
- **Verify**：`cli` 单元测试、`11` 组核心测试套件（`test-semantic-lint`、`test-rx-cli` `11/11`、`test-rx-watch` `9/9`、`test-build-modes`、`test-package-manifest`、`test-package-install`、`test-library-publish`、`test-watch-headers`、`test-watch-recovery`、`test-toolchain` `8/8`、`test-state-runtime` `33/33`）、`npm run test:rules`（`49/49`）、`REPO_RULES=PASS`（`unref=0`）、`AUDIT=PASS`

## 核心改动

- **标准 `pkg.yaml` 清单替代（[pkg.yaml](../../../packages/cli/build/pkg.yaml)、`source.json` 删除）**：按原顺序迁移 `52` 个 `exports`，以 `6` 项 `dependencies`（`workspace:./...`）与 `23` 项 `native_interfaces`（8 项按 `namespace: ["$zray"]` 声明成员解析）完整表达边界。
- **暂存路径直对齐与最后 3 条包别名清零（[source.zig](../../../packages/cli/build/source.zig)、7 个 `.zx` 文件）**：`src/arguments` 落至根并保留 `arguments/.keep` 标记，14 处目录直映射至真实逻辑路径；将 `genz/abi/model`、`cli/native_module_lookup` 与 `workspace/ignored` 改为直连实际模块路径。
- **Diff**: 11 changed（1 new `pkg.yaml` + 1 deleted `source.json` + 1 modified `.zig` + 7 modified `.zx` + 本波文档），零 `--serve` 或 worktree 残留。
