# Wave 409 (`H-barrel-2d`)

**结论**：解遮蔽并建桶 `core/column_view/list`（`list.zx -> list/offset.zx`）、补齐 12 个纯 `execution.json` 范围 `lowering_host` 目录桶、拆分 3 个 `main`/`lowering_host` 混合目录并建桶（`analysis/{types,construction,state/list}`），同时将 17 个非环遮蔽 `<dir>.zx` 重命名同层移出并建桶（共新增 **33 个 barrel**），使 `genz prefer-barrel-import` 从 `122` 降至 `59`（仅余 14 个环风险目录），且未发生体积、耗时、RSS 或所有权回退。

- **Stage1 & Verify**：`w409-stage1` `BIN=13,620,416 B`（`12.99 MB`，`Segment __TEXT=13,405,771 B < 13,418,496 B`，较 `w408-stage1` 降 `48 B`）、`smoke_stage1.py` `wall=8.93s max_rss=280MB`（`STAGE1_SMOKE=PASS`）；4-manifest `--partitions 4` `ZXC_CHECK_OWNERSHIP=1 total=0`；`TIER1_VERIFY=PASS (12/12, 633.2s)`、`packages/cli` 独立构建绿、`test-shortcut-lint` + `test-semantic-lint` 全绿；7 包 `zxc lint --no-comments` 零错误（`genz prefer-barrel-import 122 -> 59`、`genz no-barrel-bypass = 52`、`cli prefer-barrel-import = 6`、`.zx barrel-explicit-index = 0`）；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **`core/column_view/list` 解遮蔽建桶**：`list.zx` 迁为 `list/offset.zx`，更新 `bool/byte/u32.zx`、`cli/build/source.zig` 与 `pkgs/build.zig` 全目录拷贝，并改写 `compiler`/`genz`/`pkgs` 12 个消费文件经 `core/column_view/list` 导入 `readBool`/`readByte`/`readU32`。
2. **`lowering_host` 15 目录分层建桶**：直接在 12 个零 `main`/`io`/`host` 触达的 `execution.json` 专属目录建桶（`aggregate/{binding,execute}`、`capture`、`collections/workflow`、`expressions/{aggregate/execute,read}`、`continuation`、`literals`、`scope/bindings`、`state/elements`、`statements/{result,traversal/execute}`）；对混用的 `analysis/types`（`lowering/type_expression.zx`）、`analysis/construction`（`execute/execute_model.zx`）与 `analysis/state/list`（7 项迁入 `emit/`）拆分后纯净建桶（89 条消费边）。
3. **17 个非环遮蔽目录改名建桶**：将 `printer/{chunks,declaration,expression,statement,text/token}`、`host/json_codec/decode`、`types/{abi/emit,definitions/construct,state/construct}`、`inline/{selection,expression/copy}`、`expressions/{aggregate/execute/object,evaluate/endianness}`、`uniqueness/{function/demand/trace,function/levels/visit,order/expression,sites/reduce}` 同层改名并同步 `.zx`/`.rx`（含 `printer/text/emit_token.zx` 与 `token/index.zx` 合并导出 105 个 token 常量），全量建桶且零新绕过。

- **Diff**：`PROD_ZIG +6 -2 (net +4, cli/source.zig +2, pkgs/build.zig +2)`，`EFF_RX_ZX +36 (raw +687/-429, new_files=33, SEED_NET=0)`，`packages/ 311 files changed, 450 insertions(+), 506 deletions(-)`。
