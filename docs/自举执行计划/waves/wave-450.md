# Wave 450: CLI-brocli B3 全量命令统一迁移至 `std:cli` 注册表与帮助测试

**结论**：完成 `[x] B3`：将 `<source>`、`build`、`format`、`lint`、`check`、`verify`、`fpga` 全部接入统一 `std:cli` 命令树与选项/规则校验；修复 `std:cli` `root_executable` 根命令兼含子命令与位置参数的 schema 放行规则并完成三阶段按位不动点晋升 `w450-stage3`；物理删除 14 个旧手工解析与硬编码用法文件，补齐全命令 `--help`/`-h` 与错误诊断端到端测试。

- **Smoke**: `bin=12.82 MB`, `wall=9.68s`, `max_rss=334MB`（`w450-stage3`, `13,439,984 B`, SHA-256 `4475d45a6869309bddfe0e3415c40807e3273cdc563081d59f9a9dbe3466bd22`, `stage2 == stage3`；`packages/cli` 产物 `19,138,576 B`）
- **Verify**: `packages/test` 8 项定向测试全通（`test-semantic-lint` 含 `cli_help_test.ts` 29/29, `test-package-manifest`, `test-package-index`, `test-package-install`, `test-rx-cli`, `test-rx-project-cli`, `test-standard-cli`, `test-configuration-formatting`）, `test:rules 45/45`, `REPO_RULES=PASS`, `AUDIT=PASS`（`GATE=diagnosis`, `unref=0`）

## 核心改动

- **统一 CLI 注册表与参数解析链路（`packages/cli/src/arguments/`）**：新增 `spec/{compile_commands,check_commands,tool_commands,command_ids,cli_spec,index}.zx`、`prepare_argv.zx`、`validate_options.zx`、`decode_options.zx` 与 `resolve.zx`，统一覆盖全部 9 个顶层命令与 7 个 `pkg` 子命令；更新 `entry/{classify,package,check,report_unreferenced,dup_flags,model,index}.zx` 与 `package_{init,install}.zx`。
- **清理旧手写解析与更新 `std:cli`（`packages/std/src/cli/schema/validate.zx`、`packages/cli/src/`）**：`validate.zx` 放行 `root_executable` 根命令与位置参数共存；`git rm` 物理删除 `package/command/{const,usage}.zx`、`arguments/{resolve.rx,parse.rx,head,initial,scan,valid,command,model,build_options,lint_options}.zx` 及 `entry/{pkg_spec,check_spec}.zx` 共 14 档，剥离 `main.zig` 硬编码 `usage()` 与 `run.rx` 旧调用。
- **测试同步与覆盖扩展（`packages/test/`）**：更新 5 处旧用法正则匹配（`init_cases.ts`/`init_test.ts`、`comments_test.ts`、`options_test.ts`、`unreferenced_test.ts`、`workspace_test.ts`），新增 `cli_help_test.ts`（29/29 全通）。
- **Diff**: 有效 RX/ZX 净增 `+483L`（`+793/-310`，原行净减 `-110L`，删 2 份 `.rx` 与 12 份 `.zx`），手写 Zig 净减 `-9L`（`+5/-14`），零工作区残留。
