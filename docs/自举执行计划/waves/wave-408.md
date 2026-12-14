# Wave 408 (`H-barrel-2c`)

**结论**：在 `w407-stage3` 基础上完成 `ast/context`（51 成员 / 1,204 消费文件）试点及全仓零环纯依赖范围的 102 个新 barrel 建桶与消费侧改造（`genz` 93 个含 `ast/context`/`ast/expressions`/`ast/rows`，`core` 1、`lint` 1、`pkgs` 3、`cli` 4），修复 `cli/lint/source.zig` 中名为 `index/` 的目录 barrel 误报 `barrel-explicit-index`（全仓 `.zx barrel-explicit-index` 归零），将 `genz` `prefer-barrel-import` 从 `1,512` 降至 `122`（`-91.9%`）、`cli` 从 `22` 降至 `6`，未出现 `Segment __TEXT`/RSS/墙钟或所有权回退。

- **Pilot（`ast/context`）**：`w408-pilot-stage1` `BIN=12.99 MB`（`Segment __TEXT=13,404,923 B < 13,418,496 B`）、`smoke_stage1.py` `wall=9.65s max_rss=278MB`（`PASS`）、4-manifest `ZXC_CHECK_OWNERSHIP=1 total=0`、`while_loop.zx` 增量冷 `8.87s` / 热改 `5.06s`（`1 generated / 4,856 reused`）、`cli` 缓存构建 `1m35s`。
- **Verify**：`w408-stage1` `BIN=13,620,432 B`（`12.99 MB`，`Segment __TEXT=13,405,819 B < 13,418,496 B`）、`smoke_stage1.py` `wall=9.62s max_rss=281MB`（`STAGE1_SMOKE=PASS`）；4-manifest `--partitions 4` `ZXC_CHECK_OWNERSHIP=1 total=0`；`TIER1_VERIFY=PASS (12/12, 573.0s)`、`test-shortcut-lint` + `test-semantic-lint` 全绿；7 包 `zxc lint` 零错误且 `.zx barrel-explicit-index=0`；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **`genz` 纯无环目录 barrel 扩面（93 桶，已剔除混合宿主清单目录）**：完成 `ast/context` 试点后扩展至 `ast/expressions`、`ast/rows` 等 93 个非遮蔽、零 SCC 且不触及 `lowering_host` 的目录；清理 `cli/build/source.zig` 冗余单文件复制为 `addCopyDirectory`；将与 `main.json` 共存且含 `lowering_host` 成员的 15 个混合目录（含 `analysis/types`、`analysis/construction`、`analysis/state/list` 等）随 17 个 `<dir>.zx` 遮蔽目录与 14 个环风险目录统一留待 `H-barrel-2d`。
2. **清理 `core`/`lint`/`pkgs`/`cli` 残余与 3 处 `no-barrel-bypass`**：新建 `core/bytes/index`（同步 `pkgs/build.zig` 全目录拷贝与 `column_view/u32.zx`）、`lint/comments`、`pkgs/{workspace/manifest,workspace,install/archive}` 与 `cli/{cli/publication/staged,package/manifest/write,package/install,package/archive/path}` 共 9 桶并迁移跨包 VFS 引用，修复 `cli/library/{resources,inventory/write}/model.zx` 与 `package/archive/extract/model.zx` 直连绕过。
3. **修复 `index/` 命名目录的 `barrel-explicit-index` 误报**：在 `packages/cli/src/cli/lint/source.zig` 新增 `isIndexDirectoryBarrelWarning`，对解析到存在自有 `index.zx` 的目录（含工作区 `core/bytes/index`、`../intrinsics/index` 等）豁免 `.zx` 显式 `/index` 警告（仍拦截 `.../index/index` 冗余后缀），并在 `packages/test/tests/semantic_lint/barrel_test.ts` 补齐正反例回归。

- **Diff**：`PROD_ZIG +49 -40 (net +9, source.zig +45)`，`EFF_RX_ZX +2552 (raw +7414/-8000, new_files=102, SEED_NET=0)`，`packages/ 2234 files changed, 6657 insertions(+), 8041 deletions(-)`。
