# Wave 323：Part C2-a 字节串字面量 `b"..."` 默认硬门禁与全仓 `fromText` / `.bytes` 清零

## 1. 目标与边界

- **前置依赖**：`Part C1.4` 已于 Wave 322 全部关闭（累计物理删除 517 个胶水文件）。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C2.2 / §C2.3（`todos_self_hosted.md` 第 154 行子项），将 `"字面量".bytes` 与 `bytes.fromText("字面量")` 纳入默认 `zxc lint` 硬门禁，并以 **lint 诊断驱动的 span 结构化改写**（零正则）全量迁移 6 大源码包中的 `"..." .bytes` 与剩余 `fromText(...)`。
- **范围约束**：`PROD_ZIG NET=0`；复用 `w314-stage3` 引导器执行 Tier 1 全量快验；`todos_self_hosted.md` 第 154 行仍待后续 C2-b（ASCII 魔数/分散常量）与 C3（`append` / 纯线性查找 `loop`）清理完成后再勾选 `[x]`。

## 2. 改动明细（`packages/` 共 283 个文件，`+1,258/-1,212` 行，`PROD_ZIG NET=0`）

1. **`b"..."` 字节串字面量默认 lint 规则（`packages/lint/src/syntax/style/shortcut/` + `packages/test/`）**：
    - 新增 [byte_literal.zx](../../../packages/lint/src/syntax/style/shortcut/byte_literal.zx) 并接入 [check_node.zx](../../../packages/lint/src/syntax/style/shortcut/check_node.zx)：拦截 `ExprKind.Field` 且接收者为 `ExprKind.String`、字段为 `b"bytes"` 的表达式，报 `use b"..." byte string literal instead of string literal .bytes`。
    - 升级 [std_call.zx](../../../packages/lint/src/syntax/style/shortcut/std_call.zx)：对 `bytes.fromText("...")` 字符串字面量实参提示 `use b"..." byte string literal instead of bytes.fromText`，对动态字符串维持 `use .bytes instead of bytes.fromText`，并同步将本文件内部 `"..." .bytes` 全部迁至 `b"..."`。
    - 在 [shortcut_lint_test.zig](../../../packages/test/tests/ergonomics/shortcut_lint_test.zig) 新增 `C2 byte string literal lint catches string.bytes and literal bytes.fromText while allowing b"..."` 单测（`7/7` 通过）。
2. **先试点后扩面的全仓 span 结构化迁移（`cli`/`lint` → `compiler`/`genz`）**：
    - **试点（`packages/cli/src` + `packages/lint/src`）**：基于 `zxc lint --max-lines 2000` 精准行列定位做纯 span 替换（`17` 文件 `73` 处 + `std_call.zx`），重建 CLI 并验证 `test-shortcut-lint`（`7/7`）及 `cli` `test test-stores` 全绿。
    - **全量扩面（`packages/compiler/src` + `packages/genz/src`）**：以同样 lint 诊断 span 脚本改写 `compiler`（`79` 文件、`133` 处）与 `genz`（`175` 文件、`930` 处）全部 `"..." .bytes` → `b"..."`（`254` 文件 `1,063` 处），并对 `packages/genz/src/analysis/{functions/errors/query,growth/declarations/{complete,fallible,parameters,prepare,renew_fields,renew_layout,renew_optional,renew_pointer}}.zx` 共 `9` 个文件、`37` 处带别名 `text.fromText(...)` / `textBytes.fromText(...)` 迁移为 `.bytes` 并裁剪对应未用 `std:bytes` 导入。
    - 迁移后 6 个核心源码包（`core`/`lint`/`genz`/`compiler`/`cli`/`pkgs`）中 `"..." .bytes` 与 `fromText(...)` 存量均归 **`0`**，默认 `zxc lint --max-lines 2000` 全部 `exit=0`。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w323-stage1`）      | `scripts/smoke_stage1.py --bin w323-stage1`                                                                                     | **`wall=10.21s` / `max_rss=245MB` / `bin=11.38MB`**（`infer 4718ms / emit 4005ms / write 271ms`，`9343` 模块，`STAGE1_SMOKE=PASS`）                       |
| 全仓默认 `zxc lint`               | 默认 `./packages/cli/zig-out/bin/zxc lint --max-lines 2000`（`core`/`lint`/`genz`/`compiler`/`cli`/`pkgs`）                     | **`6/6` 源码包全 `exit=0`、`shortcut=0`，`fromText` 存量 `0`、`"...".bytes` 存量 `0`**                                                                    |
| 6 清单所有权审计（`w323-stage1`） | `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）                                                     | **6/6 清单全部 `exit=0, [ownership-audit] total=0`**                                                                                                      |
| 7 清单未引用检查（`w323-stage1`） | `scripts/report_unreferenced.py --bin w323-stage1`                                                                              | **`manifests=7 files=0 exports=0`**（`reachable=11944/11999`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                                                     |
