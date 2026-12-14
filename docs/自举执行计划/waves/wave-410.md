# Wave 410 (`H-barrel-2e`)

**结论**：完成 `H-barrel-2` 收官波——为 `cli` lint 补齐跨包 VFS 子桶豁免（消除 `core/column_view/list` 2 处误报并新增回归测试）、拆解并消环最后 `14` 个 `genz` 环风险目录（16 项同层/子目录迁移 + 拆出 `ast/statements/publish/` 隔绝 `cli` VFS 边界，共新增 **11 个 barrel**），使 `genz prefer-barrel-import` 从 `59` 清零至 `0`（至此 `core`/`lint`/`pkgs`/`std`/`genz` 均已清零），且体积、耗时、RSS 与所有权零回退。

- **Stage1 & Verify**：`w410-stage1` `BIN=13,620,416 B`（`12.99 MB`，`Segment __TEXT=13,405,771 B < 13,418,496 B`）、`smoke_stage1.py` `wall=8.93s max_rss=281MB`（`STAGE1_SMOKE=PASS`）；4-manifest `--partitions 4` `ZXC_CHECK_OWNERSHIP=1 total=0`；`TIER1_VERIFY=PASS (12/12, 232.7s)`、`test-shortcut-lint` + `test-semantic-lint` 全绿（含 `barrel_test.ts` 新增第 5 用例）；7 包 `zxc lint --no-comments` 零错误（`genz prefer-barrel-import 59 -> 0`、`genz no-barrel-bypass = 52`、`cli prefer-barrel-import = 6`、`.zx barrel-explicit-index = 0`）；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **跨包 VFS 子桶豁免**：`packages/cli/src/cli/lint/source.zig` 提取 `hasWorkspaceBarrelIndex` 共用辅助，使 `reportZxFilesystemBarrelIssues` 与 `isIndexDirectoryBarrelWarning` 统一识别工作区 `packages/<pkg>/src/<sub_path>/index.zx`（同时保护 `./`、`@/` 与裸 `pkg/.../index`）；同步于 `packages/test/tests/semantic_lint/barrel_test.ts` 补齐正例回归。
2. **`14` 个 `genz` 环风险目录消环与 `10+1` 桶迁移**：对 `ast/statements`（迁出 `variables/empty_variables.zx` 与 `publish/publish_{basic,binding,span}.zx` 保 `cli` 闭包最小并双建桶）、`analysis/uniqueness/order`（`placement/`）、`order/walk`（`walk.zx -> run_walk.zx` + `step/cursor.zx`）、`store/transaction`、`function/updates`、`consumer`、`expressions/evaluate`、`intrinsics/guard`、`module/workflow/execute`、`program/visit` 等 14 目录执行解耦迁移，新增 11 个 barrel 并重写消费边（0 SCC、0 `lowering_host` 扩散），同步标记 `[x] H-barrel-2`。

- **Diff**：`PROD_ZIG +23 -17 (net +6, cli/source.zig)`，`EFF_RX_ZX +18 (eff +98/-80, raw +673/-598, new_files=11, SEED_NET=0)`，`packages/ 427 files changed, 622 insertions(+), 624 deletions(-)`。
