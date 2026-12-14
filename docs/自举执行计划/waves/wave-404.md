# Wave 404 (`H-barrel-1`)

**结论**：完成 `H-barrel-1`——在 `packages/lint` 与 `packages/cli` 落地 6 条 `warning[barrel]` 规则（合并 `deep_relative` 并裁剪 `lint_facade` 死分支以守住 `13.00 MB` 二进制红线），补齐 Zig 单测与 Node CLI E2E 测试并修复 `comments_test.ts` 遗留 `b"..."` 语法，在 `packages/genz/src/analysis/` 下 3 个试点目录（`host/json_codec/decode/util`、`map_runtime/declarations/ast`、`store/epoch/ast`）建立 barrel 并全量迁移 179 个外部消费者，全部门禁通过。

- **Smoke**：试点前 `9.37s / 278MB / 12.99MB`；试点后 `8.22s / 279MB / 12.99MB`（`13,620,416 B`，`Segment __TEXT=13,417,435 B`，距 `13,418,496 B` 红线余 `1,061 B`），`STAGE1_SMOKE=PASS`。
- **Verify**：`test-shortcut-lint` `15/15 PASS`；`test-semantic-lint` `7/7` 套件全绿（含 `barrel_test.ts` `4/4` 与 `comments_test.ts` `15/15`）；`test-json-enum` / `test-json-integer` PASS；`zxc lint --no-comments`（7 核心包）`exit=0`；试点 3 `index.zx` 与子树 `no-barrel-bypass=0`；4 manifest ownership `total=0`；`Tier 1 12/12 PASS (558.4s)`；`REPO_RULES=PASS`；`AUDIT=PASS`（`unref_repo=0f/0e`）。

## 核心改动

1. **纯语法层与体积瘦身**：新增 `packages/lint/src/imports/barrel/{const.zx,model.zx,entry.rx,collect.zx}`（无 `u8[][]` 堆数组、单 `mode: u8` 折叠 `deep_relative`），移除 `lint_facade` 4 个死操作（`LoopPostfix`/`ConditionPolicy`/`LintConfig`/`LintDeepImports` 及 `LintLayout`/`LintRx`/`Naming`）与 9 个未引用旧文件，更新 `packages/lint/src/{source.zig,syntax/input.zx}`。
2. **CLI 文件系统感知检查**：更新 `packages/cli/src/cli/lint/source.zig`，支持 `@/` 双根（`pkg.yaml` 与 `src/`）、祖先与 `./` 豁免、子目录 barrel 豁免、`no-barrel-bypass`、`.zx` 跨目录自引与 `.rx` 属性检查。
3. **测试与 3 目录试点**：新增 `barrel_lint_test.zig` 与 `barrel_test.ts`（并清理 `comments_test.ts` 遗留 `b"..."`）；创建 3 个 `index.zx` 并迁移 179 个外部消费者（423 处导入，保留目录内 `./` sibling 引用）。

- **Diff**：`FILES_ZIG=2`（`+219/-6`, `NET=+213`）；`EFF_RX_ZX=-47`（raw `+281/-757`, `new_files=3`, `unref=0`, `unref_repo=0f/0e`）；四类越界 `0` 新增，`SEED_NET=+0`。
