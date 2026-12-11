# Wave 313：`Wave D2-c` 默认快捷属性硬门禁上线与表达力方案 100% 收口

## 1. 目标与边界

- **前置依赖**：全仓 6 个核心源码包（`core`/`lint`/`genz`/`pkgs`/`cli`/`compiler` 共 `12,507` 个源文件）已于 Wave 308–312 全部清零快捷属性告警。本波将 E6 快捷属性 lint 规则正式升级为 `zxc lint`（与 `zxc lint --semantic`）默认硬门禁，补齐 E2E CLI 正反例测试并正式关闭 `Wave D2 [x]` 与 [表达力与快捷属性方案](../../zx_ergonomics_and_builtin_properties_plan.md) `100% [x]`。
- **范围约束**：保留 `packages/test` 中专门测试底层运算符语义（`[0]`、`== null`、`== 0` 等）的专项固件不改；`zxc fmt` / `fmt --check` 保持纯粹排版职责不受影响；`zxc check --warn-shortcuts` 保留向后兼容 `warning[shortcut]:`；`compiler` / `genz` 零改动，CLI `PROD_ZIG` 净降行数且单文件净增受控。

## 2. 改动明细

1. **CLI 默认快捷属性硬门禁（`packages/cli/src/`）**：
    - `packages/cli/src/cli/shortcuts.zig`：为 `write`、`reportFile`、`reportSemanticTable` 增加 `fail_on_findings: bool` 参数（`error[shortcut]:` vs `warning[shortcut]:`），`reportSemanticTable` 返回检出计数；移除冗余 `sources` 导入与已废弃 `reportForInputs`。
    - `packages/cli/src/cli/lint/source.zig`：在语法与排版校验通过后的 `if (context.options.linting)` 路径默认调用 `shortcuts.reportFile(..., true, context.stderr)`，发现任意 ZX/RX 快捷属性违规时输出 `error[shortcut]:` 并返回 `.failed`（`zxc fmt` 与 `fmt --check` 路径完全豁免）。
    - `packages/cli/src/cli/loop_copy.zig`：为 `reportForSource`、`reportProgram`、`inspectFile` 增加 `fail_shortcuts: bool` 参数，`zxc lint --semantic` 传 `fail_shortcuts = true` 将层级 1 语法与层级 2 语义快捷属性违归一并升级为硬报错，`zxc check --warn-shortcuts` 保持 `warning` 兼容。
    - `packages/cli/src/main.zig`：移除批处理模式冗余 `--warn-shortcuts` 事后遍历（由 `lint/source.zig` 并发工作线程统一硬拦截），保留 `--warn-shortcuts` 标志兼容，并在单文件语义路径透传 `fail_shortcuts = options.semantic_lint`。
2. **E2E 默认硬门禁测试（`scripts/test_repo_rules.py`）**：
    - 新增 4 项 `ZxcBuiltInEnforcementProofTests`：`test_zx_shortcuts_rejected_by_default_lint`、`test_rx_shortcuts_rejected_by_default_lint`、`test_shortcuts_clean_passes_lint_and_fmt_ignores_shortcuts` 与 `test_semantic_shortcuts_rejected_by_default_semantic_lint`（共 `26/26 OK`）。
3. **遗留非本波测试记录（保持单波纯净，留待后续清理）**：
    - 扩大覆盖测试列表时观测到 2 项既有不相关格式化测试基线问题：
        - `test-configuration-formatting`（`manifest_test.ts:74`）：无效 YAML 诊断 `manifest/input/diagnostic.zx:17` 自 Wave 119 起缺少末尾 `\n`。
        - `test-zx-import-order`（`cli_test.ts:27`）：无快捷属性的 `import order` 固件经 `format_zx` 输出常规格式化提示而非 `spacing:` 行列前缀。
    - 上述两项均与快捷属性 lint 无关，本波严格守住单波范围不夹带，留作独立清理项。

## 3. 验证与性能数据

| 检查项                              | 命令 / 工况                                                                                                                        | 实测结果                                                                                                                                           |
| :---------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------- |
| 全仓默认 `zxc lint`                 | 默认 `./packages/cli/zig-out/bin/zxc lint --max-lines 2000`（无 `--warn-shortcuts`）                                               | **`core` 257、`lint` 151、`genz` 5,082、`pkgs` 117、`cli` 1,543、`compiler` 5,357（共 12,507 文件）+ `cli/website` 示例全部 `exit=0, findings=0`** |
| 仓规与默认门禁 E2E                  | `python3 scripts/test_repo_rules.py`                                                                                               | **`26/26 OK`**（含 4 项新增 ZX/RX/semantic/`fmt` 门禁测试）                                                                                        |
| Stage1 冒烟（`STAGE0=w310-stage3`） | `scripts/smoke_stage1.py --bin w310-stage3`                                                                                        | **`wall=9.86s` / `max_rss=250MB` / `bin=11.38MB`**（`STAGE1_SMOKE=PASS`）                                                                          |
| 6 清单所有权审计                    | `ZXC_CHECK_OWNERSHIP=1`（`w310-stage3`：`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                         | **6/6 清单全部 `[ownership-audit] total=0`**                                                                                                       |
| 7 清单未引用检查                    | `scripts/report_unreferenced.py --bin w310-stage3 --fail-on-findings`                                                              | **`manifests=7 files=0 exports=0`**（`reachable=12459/12514`）                                                                                     |
| 编译器 & CLI & `packages/test`      | `compiler`（`test-rx test`）；`cli`（`test test-stores`）；`packages/test` 20 套（19 `ReleaseSmall` + `test-arena` `ReleaseSafe`） | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · `20/20` 常规套件全绿**                                                                                |
| 硬门禁审计                          | `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve`                           | **`REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=-3`）                                                                                          |
