# Wave 405 (`H-barrel-2a`)

**结论**：完成 `H-barrel-2` 第一批扩面——修复 `.zx` 同名文件遮蔽 `/index.zx` 优先级误报、清零 `cli` ZX `barrel-explicit-index`（8 处）与 `barrel-self-import`（2 处）并打断 `scopes/rules/naming` 类型环，同步清零 `core`（7 目录）、`lint`（10 目录）、`pkgs`（9 目录，含 3 处 `index.zx` 迁入）与 `cli`（14 新 barrel + 3 同目录 co-locate + 8 处 VFS 消费者）的非 VFS barrel 告警。

- **Smoke**：`BIN_BYTES=13,620,416 B`（`12.99 MB`，`Segment __TEXT=13,417,435 B < 13,418,496 B`）、`wall=9.49s`（门限 `≤ 12s`）、`max_rss=278MB`（门限 `≤ 1200MB`），沿用固定 `stage0` (`w403-stage3`，本波未晋升)。
- **Verify**：`TIER1_VERIFY=PASS (12/12, 604.3s)`、`pkgs build PASS`、`test-shortcut-lint` + `test-semantic-lint` 全绿（含 `.zx` 遮蔽目录回归用例）、4-manifest `ZXC_CHECK_OWNERSHIP=1 total=0`、`7 包 CORE_LINT_RC=0`（`lint`/`pkgs` 0 告警，`core` 仅余 1 处 `barrel-min-sources`，`cli` 余 23 处 VFS 映射及 RX 遗留）、`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **规则与类型环修复**：更新 `packages/cli/src/cli/lint/source.zig`（`directFileExists` 优先识别 `foo.zx` 避免与 `foo/` 混淆触发伪 `barrel-self-import`），在 `packages/test/tests/semantic_lint/barrel_test.ts` 补齐遮蔽回归测试；重整 `cli/project/scopes/{rules/naming/compiled.zx,bind.zx}` 解除类型环，并清零 `cli` ZX 8 处显式 `/index` 与 2 处自导。
2. **非 VFS Barrel 扩面与 Co-locate 迁移**：新建 `core` 7 份、`lint` 9 份、`pkgs` 6 份 + `git mv` 3 份、`cli` 14 份 `index.zx` 桶，并按分形原则合并 4 处同目录单源包装（`lint/layout/projection`、`cli/configuration/{format_index,same_manifest}`、`cli/native_sources/references/zig_ast` 及 `cli/build/source.json`）。
3. **消费者收敛与边界划分**：全量迁移 `core`/`lint`/`pkgs`/`cli` 对应外部导入（含 `core/facade/exports.zx` 与 8 处 `cli` VFS 消费者）并用 `zxc fmt --write` 收口；余下 23 处 VFS 映射告警与全量 `genz` barrel 扩面顺延至 `H-barrel-2b`（`todos_self_hosted.md` 保持 `[ ] H-barrel-2`）。

- **Diff**：`PROD_ZIG +9 -4 (net +5, MAX_SINGLE=+5 source.zig)`，`EFF_RX_ZX +95 (raw +751/-605, net +146, new_files=38, SEED_NET=0)`。
