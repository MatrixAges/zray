# Wave 468: EU-3b — `packages/pkgs` 首批试点迁至标准 `pkg.yaml`

**结论**：基于新基准 `w467-stage3` 完成 `packages/pkgs` 试点迁移，删除 [source.json](../../../packages/pkgs/build/source.json) 并替换为完全符合公开规范的 [pkg.yaml](../../../packages/pkgs/build/pkg.yaml)（`exports` + `workspace:./...` 依赖 + `native_interfaces`），实测所有生成 `.zig` 文件逐字节完全一致、耗时与 RSS 持平、全仓未引用检查继续归零。

- **Build / Parity**：`PARITY_EXACT=PASS`（100% 字节一致）；冷生成 `0.11s`、`66.09 MB` RSS（迁移前 `0.11s`、`67.47 MB`）；`packages/cli` 编译 `45.89s` / `18,990,192 B`（`+0 B`）
- **Verify**：`zxc lint pkg.yaml`、9 组 `packages/test` 包/锁/归档/索引/发布套件、`cli` 测试、`npm run test:rules`（`49/49`）、`REPO_RULES=PASS`（`unref=0`）、`AUDIT=PASS`

## 核心改动

- **标准包清单替代私有 JSON（[pkg.yaml](../../../packages/pkgs/build/pkg.yaml)、`source.json` 删除）**：以 `exports` 声明 `index_native`/`lock_constants`/`lock_validate` 3 个入口，以 `dependencies`（`core`/`compiler_path`）与 `native_interfaces`（`memory`/`memory/columns`）替代私有 `roots` 字段。
- **构建与缓存指纹接线（[packages/pkgs/build.zig](../../../packages/pkgs/build.zig)、[cache_identity.zig](../../../packages/cli/build/cache_identity.zig)）**：切换暂存与 `cache_identity` 追踪输入至 `pkgs/build/pkg.yaml`。
- **Diff**: 5 changed（1 new `pkg.yaml` + 1 deleted `source.json` + 2 modified `.zig` + 本波文档），零 `--serve` 或 worktree 残留。
