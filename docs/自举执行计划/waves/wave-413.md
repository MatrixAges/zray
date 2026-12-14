# Wave 413 (`H-barrel-3c`)

**结论**：完成 `H-barrel-3` 收官波——消环并迁移 `compiler` 余留全部 `29` 个单目录环目录（33 项子目录/改名迁移 + `semantic/types/index` 迁名为 `hash_index` 消除与 `types/index.zx` 解析冲突 + `core/constant/index.zx` 与 `lint/source` `applyEdits` 收口 5 处跨包导入，共新增 **24 个 barrel**），将 `compiler prefer-barrel-import` 从 `226` 清零至 `0`（至此 `core`/`lint`/`pkgs`/`std`/`genz`/`compiler` 均已清零），同步勾选 `[x] H-barrel-3`。

- **Stage1 & Verify**：`w413-stage1` `BIN=13,603,984 B`（`12.97 MB`，`Segment __TEXT=13,400,683 B < 13,418,496 B`，余量 `17,813 B`）、`smoke_stage1.py` `wall=9.95s max_rss=281MB`（`STAGE1_SMOKE=PASS`）；4-manifest `--partitions 4` `ZXC_CHECK_OWNERSHIP=1 total=0`；`TIER1_VERIFY=PASS (12/12, 254.2s)`、`test-shortcut-lint` + `test-semantic-lint` 全绿；7 包 `zxc lint --no-comments` 零错误（`compiler prefer-barrel-import 226 -> 0`、`compiler total 267 -> 41`、`no-barrel-bypass = 33`、`barrel-self-import = 1`、`.zx barrel-explicit-index = 0`）；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **`29` 个单目录环解耦与 `cli/build/source.zig` 适配**：完成 33 项解耦迁移（含 `traversal/walk.zx -> run_walk.zx` 及 `next.rx` `$ctx.run_walk`、`zx/modules/project/target/{classify,route}` 子目录化并在 `cli/build/source.zig` 补充 `const.zx`/`direction.zx`/`index.zx`），在 `analyzer/{source,collections/building,statements/scopes}`、`verification/scalar`、`runtime/snapshots`、`inference/{fields,solve,optional,object_closure}`、`schema/tree` 等 23 目录建桶（另 6 目录迁移后自清免建桶，Tarjan SCC=0）。
2. **命名冲突消解与跨包收口**：`zx/analysis/semantic/types/index/` 重命名为 `hash_index/`（44 处 `.zx`/`.rx` 同步），解除与新建 `types/index.zx` 冲突；新增 `packages/core/src/constant/index.zx` 并为 `packages/lint/src/source/index.zx` 补齐 `applyEdits`，清零 `compiler` 最后 5 处跨包 `prefer-barrel-import`。

- **Diff**：`PROD_ZIG +3 -0 (net +3, cli/build/source.zig)`，`EFF_RX_ZX +61 (eff +150/-89, raw +1304/-1271, new_files=24, SEED_NET=0)`，`packages/ 657 files changed, 1125 insertions(+), 1265 deletions(-)`。
