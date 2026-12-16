# Wave 451: CLI-brocli B4 文档同步、commandsInfo 校验与 FS-1 契约收口

**结论**：完成 `[x] B4` 并全量收口 `CLI-brocli`（`B1`–`B4` `[x]`）：在 `packages/cli` 暴露 `zxc --commands-json` 实时导出 `"std:cli"` `commandsInfo` 全量 17 项命令元数据；同步更新 `packages/std/README.md`、`packages/cli/README.md` 与四语官网文档 `packages/website/content/docs/{en,zh,ja,ko}/cli.md`；将 `commandsInfo` 与文档一致性断言接入 `test-semantic-lint`，并在 `packages/std/README.md` 与 `docs/todos_self_hosted.md` 对齐 `FS-1` `"kind": "source"` 复用契约。

- **Smoke**: `bin=12.82 MB`, `wall=9.33s`, `max_rss=334MB`（沿用固定基线 `w450-stage3`；`packages/cli` 产物 `19,138,672 B`）
- **Verify**: `packages/test` 定向套件全通（`test-semantic-lint` 含 `cli_help_test.ts` + `commandsInfo` 5 档文档校验 30/30, `test-standard-cli`, `test-package-manifest`, `test-rx-cli`）, `test:rules 45/45`, `REPO_RULES=PASS`, `AUDIT=PASS`（`GATE=diagnosis`, `unref=0`）

## 核心改动

- **`commandsInfo` CLI 元数据自省（`packages/cli/src/arguments/{commands_info.zx,entry/classify.zx}`）**：纯 ZX 构造 17 项注册命令 `{path, summary}` JSON 并通过 `--commands-json` 输出，零修改 `main.zig` 与手写 Zig。
- **标准库、CLI 与多语文档同步（`packages/std/README.md`、`packages/cli/README.md`、`packages/website/content/docs/{en,zh,ja,ko}/cli.md`、`docs/todos_self_hosted.md`）**：补充 `std:cli` 与 `"kind": "source"`（`FS-1`）契约，全量补齐 16 项非根命令路径与 `--help`/`-h` 用法。
- **自动化一致性门禁（`packages/test/build/semantic_lint.zig`、`packages/test/tests/semantic_lint/cli_help_test.ts`）**：校验 `--commands-json`（17 项无重无空）、`--help` 输出与 5 份 CLI 文档及 `std/README.md` 完全一致。
- **Diff**: 有效 RX/ZX 净增 `+71L`（新增 `commands_info.zx`），零手写 Zig 改动，零工作区残留。
