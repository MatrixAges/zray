# Wave 406 (`H-barrel-2b`)

**结论**：完成 4 个零回退高扇入 `genz` 目录（`ast/statements/builder`、`printer/model`、`ast/snapshot`、`ast/fields`）的 barrel 建桶与全仓消费者迁移，使 `genz` `prefer-barrel-import` 从 `1,934` 降至 `1,512`（`-422`，同步减少 `compiler` 3 处与 `cli` 1 处）且 `Segment __TEXT=13,417,435 B` 保持零增；并通过 `ast/context` 试点定位出跨清单大桶触发 ABI 死类型与 uniqueness 扩面的根因，顺延至独立编译器优化步 `H-barrel-opt` 后再全量扩面。

- **Smoke**：`BIN_BYTES=13,620,416 B`（`12.99 MB`，`Segment __TEXT=13,417,435 B < 13,418,496 B`）、`wall=8.74s`（基线 `9.51s`，门限 `≤ 12s`）、`max_rss=280MB`（基线 `280MB`）；`while_loop.zx` 增量探针基线 `1 generated, 4352 reused (10.42s)` → 建桶后 `0 generated, 4856/4353 reused (11.10s)` 无扇出；沿用固定 `stage0` (`w403-stage3`)。
- **Verify**：`TIER1_VERIFY=PASS (12/12, 628.5s)`、`test-shortcut-lint` + `test-semantic-lint` 全绿、4-manifest `ZXC_CHECK_OWNERSHIP=1 total=0`、`7 包 CORE_LINT_RC=0`、`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **4 个零回退高扇入目录迁入**：新建 `ast/statements/builder`（19 默认导出 + 5 具名类型，540 消费者）、`printer/model`（`git mv model.zx model/ast.zx` + 10 枚举 + 12 类型，1,018 消费者）、`ast/snapshot`（33 消费者含 `cli/abi/printer_input.zx`）与 `ast/fields`（249 消费者）的 `index.zx` 桶，并更新 `packages/cli/build/source.zig` VFS 目录拷贝。
2. **`ast/context` 试点实证与回退止损**：单独试点 `ast/context/index.zx`（1,199 消费者）虽 `wall=8.84s`、`max_rss=279MB`，但未调用 re-export 进入 `main/types/abi_00` 引入 `+6` 个死结构体（`Segment __TEXT` 升至 `13,424,683 B`，突破 `13.00 MB` 仅余的 `1,061 B` 裕度），且仅 `host` 使用的 `invoke.zx` 经 `uniqueness/topology/active.zx` 污染 `execution` 使 `ast/expressions/{block,call}` 多出 `reserve([]const u8)`。
3. **路线调整**：完整回退 `ast/context` 并清理迁移脚本后在 `todos_self_hosted.md` 新增前置项 `H-barrel-opt`（先在编译器与 `genz` 中于 `TypeDefinitions.build` 与 `active.zx` 前裁剪不可达 barrel 导出并晋升 `stage0`，再继续 `ast/context`/`ast/expressions`/`ast/rows` 与其余 `genz` 目录）。

- **Diff**：`PROD_ZIG +1 -15 (net -14, packages/cli/build/source.zig)`，`EFF_RX_ZX +113 (raw +2505/-3403, net -898, new_files=4, SEED_NET=0)`。
