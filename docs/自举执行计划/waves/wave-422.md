# Wave 422 (`H-lint-ssot-3`: Rename `zxc fmt` to `zxc format` & Strip `.zx`/`.rx` From `scripts/format.mjs`)

**结论**：完成 `H-lint-ssot-3`——正式将 CLI 子命令与诊断统一更名为 `zxc format` 并彻底废除 `zxc fmt`，从 `scripts/format.mjs` 剥离 `.zx`/`.rx` 分支（仅保留 `.zig`/`.zon` 的 `gpu-code-spacer`），修复 `package.json` `format*` / `lint-staged` 钩子直调 `zxc format` 及两处格式化诊断不一致，全仓文档与测试原子同步通过。

- **Stage1 & Verify**：`w422-stage1`（`-Doptimize=ReleaseSmall`）`BIN=12,963,760 B`（`12.36 MB` <= `13,631,488 B`），`Segment __TEXT=12,759,342 B`；`smoke_stage1.py` `wall=10.24s max_rss=280MB`（`STAGE1_SMOKE=PASS`）；`pnpm run format:check` `exit=0`；`test-configuration-formatting` + `test-rx-formatting` + `test-zx-import-order` + `test-semantic-lint` + `test-shortcut-lint` 全绿；`test_repo_rules` `32/32`；`TIER1_VERIFY=PASS (12/12, 629.0s)`；`REPO_RULES=PASS`、`AUDIT=PASS (unref_repo=0f/0e)`。

## 核心改动

1. **CLI 更名与诊断修复（`packages/{cli,compiler,lint}/`）**：将 `arguments/const.zx` 的 `command_format` 改为 `"format"` 并同步 `command/const.zx`、`format_status.zx`、`compiler/src/root.zig`、`lint/src/{source/first_edit,syntax/style/header}.zx` 与 `generate_keywords.py`；在 `compiler/src/root.zig` 新增单遍 `lintAndFormatSource` 保留导入排序 `spacing` 精确行号诊断，`formatSource` 兼容 `.state.zx`，并在 `format_report.zx` 确保配置诊断以 `\n` 结尾。
2. **脚本瘦身与全仓测试/文档同步（`scripts/format.mjs`、`package.json`、`packages/test/`、`docs/`）**：删除 `format.mjs` 全部 `.rx`/`.zx` 处理；`package.json` 新增 `format:zray` / `format:zray:check` 并让 `lint-staged` 直调 `zxc format --write`；迁移 `formatting/`、`semantic_lint/` 与 `test_repo_rules.py` 并新增拒绝旧 `zxc fmt` 断言（补充 `cli_test.ts` `zeta.d.zx` 声明）；原子更新 `README.md`、`AGENTS.md`、`rules/`、`skills/` 与 4 语种官网文档，勾选 `[x] H-lint-ssot-3`。

- **Diff**：`PROD_ZIG +17 -3 (NET=+14, SEED_NET=0)`，`EFF_RX_ZX +10 (eff +17/-7, raw +23/-6 net +17, unref_repo=0f/0e)`。
