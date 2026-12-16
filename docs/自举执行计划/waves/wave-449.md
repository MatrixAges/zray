# Wave 449: CLI-brocli B2 试点迁移 pkg、check-rx 与 report-unreferenced

**结论**：完成 `[x] B2`：在 `packages/cli` 试点将 `zxc pkg`（7 个子命令）、`check-rx` 与 `report-unreferenced` 全部迁至 `"std:cli"` 结构化解析与自动帮助/错误渲染；同步清理 `main.zig` 硬编码用法与 `report-unreferenced` 特殊前导分支、`package/manifest/init/options.zx` `in[1]` 裸下标及 `compiler/build/report_unreferenced.zig` 二次参数解析，并修复未引用分析漏扫嵌入标准库源码目录问题。

- **Smoke**: `bin=12.82 MB`, `wall=9.68s`, `max_rss=334MB`（沿用固定基线 `w448-stage3`；`packages/cli` 产物 `19,135,136 B`）
- **Verify**: `packages/test` 7 项定向测试全通（`test-package-manifest`, `test-package-index`, `test-package-install`, `test-rx-cli` 11/11, `test-rx-project-cli` 9/9, `test-semantic-lint` 含 `unreferenced_test` 6/6, `test-standard-cli`, 含 `test-state-runtime` 33/33）, `test:rules 45/45`, `REPO_RULES=PASS`, `AUDIT=PASS`（`GATE=diagnosis`, `unref=0`）

## 核心改动

- **`pkg` / `check-rx` / `report-unreferenced` 迁入 `std:cli`（`packages/cli/src/arguments/entry/`、`packages/cli/src/arguments/package_{init,install}.zx`、`packages/cli/src/package/manifest/init/options.zx`）**：新增 `pkg_spec.zx`、`check_spec.zx`、`report_unreferenced.zx`、`dup_flags.zx` 与 `index.zx` 桶文件；`package.zx` / `check.zx` / `classify.zx` 改用 `CliSpec` + `parse` 统一分派子命令、帮助与错误诊断，消除原始切片下标解析。
- **`main.zig` 与 `report-unreferenced` 去重收口（`packages/cli/src/main.zig`、`packages/compiler/src/zx/modules/unreferenced.zig`、`packages/compiler/build/report_unreferenced.zig`）**：移除 `main.zig` 早退特判与硬编码用法字符串，补充非零退出前 `stdout.flush()`；`unreferenced.zig` 改用结构化 `ReportsOptions` + `runReports`，删除手动 `argv` 循环与 `report_unreferenced.zig` `forward_args` 重建。
- **语义未引用过滤（`packages/compiler/src/zx/modules/standard_sources.zig`、`unreferenced.zig`）**：补充 `isSourcePath` 并在 `recordRxGraph`/`recordZxProject` 排除内建源码目录，防止 `std/src/cli/*.zx` 泄漏进用户项目 `--report-unreferenced`。
- **Diff**: 有效 RX/ZX 净增 `+394L`（`+518/-124`，新增 5 个 `.zx` 模块），手写 Zig 净减 `-17L`（`+66/-83`），零工作区残留。
