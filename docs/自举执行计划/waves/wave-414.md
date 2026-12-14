# Wave 414 (`H-barrel-4a`)

**结论**：清零 `core`（`1 -> 0`）、`compiler`（`41 -> 0`）与 `genz`（`164 -> 0`）全部剩余 `206` 条 `warning[barrel]`，至此 `core`/`lint`/`pkgs`/`std`/`genz`/`compiler` 6 大核心与编译器包全面实现 `0` barrel 警告（全仓仅余 `cli` `329` 条留待 `H-barrel-4b` 收口）。

- **Stage1 & Verify**：`w414-stage1` `BIN=13,603,984 B`（`12.97 MB`，`Segment __TEXT=13,400,667 B < 13,418,496 B`，余量 `17,829 B`）、`smoke_stage1.py` `wall=9.88s max_rss=282MB`（`STAGE1_SMOKE=PASS`）；4-manifest `--partitions 4` `ZXC_CHECK_OWNERSHIP=1 total=0`；`TIER1_VERIFY=PASS (12/12, 215.0s)`、`test-shortcut-lint` + `test-semantic-lint` 全绿；7 包 `zxc lint --no-comments` 零错误（`core=0`, `lint=0`, `pkgs=0`, `std=0`, `genz=0`, `compiler=0`, `cli=329`）；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **`core`（`1 -> 0`）**：删除 `core/row_buffer/index.zx` 单来源空壳，将 `compiler` 中 3 处引用直连 `core/row_buffer/capacity`。
2. **`compiler`（`41 -> 0`）**：扩展 `zx/frontend/parser/imports/index.zx` 并迁移全部 32 处 `no-barrel-bypass` 导入；将 `backends/zig/fingerprint/index.zx` 改名为 `hash.zx` 并更新 3 处 `.rx` 调用；删除 `zx/modules/semantic_cache/restoring/index.zx`（`requireAllocation` 移入 `restoring/model.zx` 并同步 `restore.rx`），顺带清零 `facade/library.zx` 旁路。
3. **`genz`（`164 -> 0`）**：清理全部 10 个历史 RX 跳板 `index.zx`——直连消除 3 处（`functions/precondition/execute`、`simd/execute`、`functions/body/execute`）、改名为域辅助 5 处（`invocation/execution/state_value.zx`、`parallel/worker/execute/types.zx`、`sorting/worker/execute/rows.zx`、`transform/{publication,execute}/rows.zx`），并在 `tasks/worker/execute` 与 `iteration/workflow/execute`（将 `Value` 移至 `iteration/result/finish/model.zx` 解除单环）重建合规纯本地 barrel 及迁移全量 `.zx`/`.rx` 调用。

- **Diff**：`PROD_ZIG +0 -0 (net +0)`，`EFF_RX_ZX +3 (eff +122/-119, raw +195/-208 net -13, new_files=1, SEED_NET=0)`，`packages/ 102 files changed, 201 insertions(+), 199 deletions(-)`。
