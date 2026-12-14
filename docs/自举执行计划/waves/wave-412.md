# Wave 412 (`H-barrel-3b`)

**结论**：修复 `./index` 子目录 barrel 的 `barrel-self-import` 误报（+ `barrel_test.ts` 第 6 回归用例），并迁移解耦 `compiler` 余留 **40 个**非单目录环目录（20 个无环遮蔽、14 个互环 SCC1/SCC2、`backends/verilog/layout` 及 5 个 CLI 部分拷贝目录，共 26 项移动与 **40 个新 barrel**），使 `compiler prefer-barrel-import` 从 `300` 降至 `226`、`barrel-self-import` 从 `3` 降至 `1`（仅余 29 个单目录环待 `H-barrel-3c` 收口）。

- **Stage1 & Verify**：`w412-stage1` `BIN=13,604,000 B`（`12.97 MB`，`Segment __TEXT=13,400,603 B < 13,418,496 B`，余量 `17,893 B`）、`smoke_stage1.py` `wall=9.82s max_rss=281MB`（`STAGE1_SMOKE=PASS`）；4-manifest `--partitions 4` `ZXC_CHECK_OWNERSHIP=1 total=0`；`TIER1_VERIFY=PASS (12/12, 256.8s)`、`test-shortcut-lint` + `test-semantic-lint` 全绿（含 `barrel_test.ts` 6/6）；7 包 `zxc lint --no-comments` 零错误（`compiler prefer-barrel-import 300 -> 226`、`barrel-self-import 3 -> 1`、`no-barrel-bypass = 33`、`.zx barrel-explicit-index = 0`）；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **`./index` 子目录 barrel 自引豁免**：扩展 `packages/cli/src/cli/lint/source.zig` `isIndexDirectoryBarrelWarning`，对 `barrel-self-import:` 在且仅在 `norm == "./index"` 且 `<dir>/index/index.zx` 存在时豁免，并于 `barrel_test.ts` 补齐正反双例验证。
2. **CLI 部分拷贝适配与 26 项解耦迁移**：`cli/build/source.zig` 将 `inputs/snapshot` 改为 `addCopyDirectory` 并更新 `file_versions/mark/mark.zx`、`compiled/constants/const.zx`、`compiled/identity/index.zx`、`specifier/index.zx`；将 20 个无环遮蔽 `<dir>.zx` 同层改名、2 个 SCC 枢纽（`capability/hook/check_hook_context.zx`、`building/fields/fields.zx`）与 4 个 CLI 边界文件迁入子目录并同步 `.zx`/`.rx`（含 `app_state/imports.rx` `$ctx.parse_imports` 与 `ir/prepare.rx` `$ctx.project_layout`）。
3. **40 个 Clean/SCC 目录全量建桶**：在 20 解遮蔽、14 SCC1/SCC2、`backends/verilog/layout` 与 5 部分拷贝目录（含 `zx/frontend/lexer/index.zx` 同步重导出）建立 `index.zx`，重写 253 文件 / 318 条消费边且 Tarjan SCC=0。

- **Diff**：`PROD_ZIG +14 -5 (net +9, cli/source.zig +7, cli/build/source.zig +2)`，`EFF_RX_ZX +42 (eff +72/-30, raw +624/-450, new_files=40, SEED_NET=0)`，`packages/ 293 files changed, 496 insertions(+), 527 deletions(-)`。
