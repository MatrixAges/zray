# Wave 415 (`H-barrel-4b`)

**结论**：清零 `packages/cli` 全部剩余 `329` 条 `warning[barrel]`，至此全仓 `core`/`lint`/`pkgs`/`std`/`genz`/`compiler`/`cli` 7 大核心包在 `zxc lint --no-comments` 下实现 **`0` barrel 警告**，同步勾选 `[x] H-barrel-4`。

- **Stage1 & Verify**：`w415-stage1` `BIN=13,603,984 B`（`12.97 MB`，`Segment __TEXT=13,400,667 B < 13,418,496 B`，余量 `17,829 B`）、`smoke_stage1.py` `wall=9.19s max_rss=281MB`（`STAGE1_SMOKE=PASS`）；`compiler` + `cli` 共 8 个 manifest `ZXC_CHECK_OWNERSHIP=1 total=0`；`TIER1_VERIFY=PASS (12/12, 103.8s)`、`test-shortcut-lint` + `test-semantic-lint` 全绿；7 包 `zxc lint --no-comments` 全 `exit=0` 且 `0 warning[barrel]`；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **特殊目录与显式路径清理**：删除 `cli/sources/discovery/index.zx` 并替换 `load_import.rx` 为 `Discovery.Target.Deferred`；将 `package/{install,graph}/effects/index.zx` 扁平化为 `effects.zx`（同步 `package/graph/effects.zx` 相对路径与 3 处 `install/*.rx` 显式 `/index`）；修正 `cli/library/retirement/plan.rx` 显式 `/index`。
2. **5 个多调用目录重建纯本地 barrel + `ops.zx`**：将 `cli/build/workspace`、`cli/compilation`、`cli/lint`（将 `CommandInput` 移入 `cli/lint/data.zx` 解除与 `cli/configuration` 的循环依赖）、`cli/project/scopes`、`cli/watch/observation` 拆出 `ops.zx` 与合规本地 `index.zx`，合并迁移全部外部 `.zx`（清零末尾 4 处 `prefer-barrel-import` 与全部旁路）及 `.rx` 调用。
3. **23 个纯 RX 跳板 `index.zx -> ops.zx`**：批量重命名其余 23 个历史 RX 跳板为 `ops.zx`，同步其内部 `standard/path` 与 `compilation` barrel 导入及 91 个 `.rx` 文件中 120 处自引与 `/index` 引用。

- **Diff**：`PROD_ZIG +0 -0 (net +0)`，`EFF_RX_ZX -1 (eff +190/-191, raw +267/-258 net +9, new_files=8, SEED_NET=0)`，`packages/ 178 files changed, 247 insertions(+), 258 deletions(-)`。
