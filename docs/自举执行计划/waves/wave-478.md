# Wave 478: 迁出 `cli/lint/{policy,barrel}.zig` 策略与 Barrel 检查至纯 RX/ZX（`-938L` Zig，删 2 文件）

**结论**：将 [policy.zig](../../../packages/cli/src/cli/lint/policy.zig)（673L）与 [barrel.zig](../../../packages/cli/src/cli/lint/barrel.zig)（352L）端到端拆解为“纯语法/AST 分析（`packages/lint`）+ `std:fs`/`@/standard/path` 文件系统校验（`packages/cli`）”纯 RX/ZX 实现并物理删除两份 `.zig`，`PROD_ZIG_NET=-938`（`DEL_FILES=2`）、`test-semantic-lint`（含 barrel/policy/cli_help 10 套件）、`verify_tier1`（12/12）与 `--wave-gate` 全绿。

- **Self-Hosting / Perf**: `PROD_ZIG +89/-1027`（`NET=-938`, `DEL_FILES=2`, `MAX_SINGLE=+50`, `SEED_NET=0`, `entries.zig=+0`, `mutable_opaque=+0`, `zig:*=+0`）；`STAGE1_SMOKE=PASS`（`wall=10.21s`、`max_rss=334MB`、`bin=12.83MB`，CLI `19,042,128 B`）；`verify_tier1.py` `345.4s`
- **Verify**: `test-semantic-lint` 10/10 套件全过（`lint comments` 16/16、`semantic lint` 13/13+15/15、`barrel lint`、`policy lint` 4/4、`cli help` 31/31 等）；新旧源全量 `zxc lint` 零报错；`verify_tier1.py` **12/12**；`npm run test:rules` **49/49**；`REPO_RULES=PASS`（`unref=0`）；`AUDIT=PASS POW=PASS`

## 核心改动

- **纯语法与 AST 策略分析层（`packages/lint`）**：新增 `packages/lint/src/policy/`（13 个 `.zx`/`.rx` 模块），复用 `rx/syntax/document/parse` 与 `zx/frontend/parser` AST/体模型实现文件名、`rx` 属性/`memory.*`、`.d.zx` 边界、`micro-wrapper`、`.zx` 导入与 `memory`/`zig:*` 逃生检测，经现有 [facade.rx](../../../packages/lint/src/facade/facade.rx) `Op.LintPolicy` 与 [source.zig](../../../packages/lint/src/source.zig) `analyzePolicy` 暴露（零新增 `entries.zig` 入口）；[comments/index.zx](../../../packages/lint/src/comments/index.zx) 补齐 `locate` 桶导出。
- **文件系统 Barrel 检查与诊断格式化层（`packages/cli`）**：新增 `packages/cli/src/cli/lint/policy/`（12 个 `.zx`/`.rx` 模块），通过 `std:fs` 与既有 `@/standard/path` 复刻 `@/` 别名根查找、`no-barrel-bypass`/`prefer-barrel-import`/工作区桶检测与 `.d.zx` 原生接口回溯，经现有 [lint_io_ops.rx](../../../packages/cli/src/cli/facade/lint_io_ops.rx) `Operation.PolicyCheck` 接入，更新 [source.zig](../../../packages/cli/src/cli/lint/source.zig)/[semantic.zig](../../../packages/cli/src/cli/lint/semantic.zig)/[batch.zig](../../../packages/cli/src/cli/lint/batch.zig) 并物理 `git rm` `policy.zig` 与 `barrel.zig`。
- **Diff**: `总 Zig 净删行 -938`（`+89/-1027`，删 `policy.zig` `-673L`、`barrel.zig` `-352L`），`单文件最大 Zig 净增 +50`（`packages/lint/src/source.zig`），`seed Zig 净变 +0`；零 `--serve` 或 worktree 残留。
