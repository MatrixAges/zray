# Wave 311：`Wave D1` `genz` 终闭环与 `Wave D2-a`（`pkgs`/`cli` 快捷属性迁移）

## 1. 目标与边界

- **前置依赖**：基于 Wave 310 晋升的 `w310-stage3`（SHA-256 `ebba8e0d3a0fffbf862a2a15333f4502592ea591db982bdb4a0d21f988568814`，内置 RX 立即索引解析修复），收口 `packages/genz/src` 剩余 `7` 处 `.rx` 延迟索引快捷属性遗址并勾选 `Wave D1 [x]`，同时完成 `packages/pkgs/src` 与 `packages/cli/src` 全量存量改造、冗余 `std:*` 导入裁剪及 E5 排版统一（`Wave D2-a`）。
- **严格约束**：保持 `.zig` 生产与测试零改动（`PROD_ZIG NET=0`），将 `packages/compiler/src`（`4,343` 处告警）、`packages/test`、`empty_check.zx`/`zero_check.zx` 边界防护及默认快捷属性硬门禁留作下波 `Wave D2-b` 收口。

## 2. 改动明细（872 文件，`PROD_ZIG NET=0`）

1. **`packages/genz/src` 最终 6 文件 7 处 `.rx` 站点闭环（`Wave D1 [x]`）**：
    - 改用 `.first`/`.last`/`.isEmpty`/`.isNotEmpty`/`.isNull`/`.isNotNull`/`.value` 等零成本快捷属性，完成：
        - `packages/genz/src/analysis/scope/node_headers/check.rx`（`line 43`）
        - `packages/genz/src/zx/iteration/result/finish/execute/prepare.rx`（`line 30`）
        - `packages/genz/src/zx/iteration/workflow/execute/{body,emit_update,finish_result,first_condition}.rx`
    - 在 `docs/todos_self_hosted.md` 正式勾选 **`Wave D1 [x]`**。
2. **`packages/pkgs/src` 全包改造（56 修改文件：`51 .zx + 5 .rx`，`145 -> 0` 告警）**：
    - 将全包 `117` 源文件快捷属性全部清零，对 `registry/package.zx:22` 对象 `.length` 字段使用 `in.length.isZero`，清理 `select_{constrained,rows}` 流敏感收窄后的冗余 `.orFalse`/`.orZero`/`.orEmpty`，并安全裁剪 `3` 条未使用 `std:*` 导入。
3. **`packages/cli/src` 全包改造（810 修改文件：`551 .zx + 259 .rx`，`921 -> 0` 告警）**：
    - 将全包 `1,543` 源文件快捷属性全部清零，修正流敏感收窄后冗余 `.isNull`/`.isNotNull`/`.or*`（`observed_file.rx`、`workflow/ready.zx`、`externals/row.zx`、`decode_file.zx`、`decode_mapping.zx`、`inventory/read/decode.zx`）、`.map(...)` 块返回显式类型（`manifest/decode/own.zx`、`project/scope/own.zx`、`retain_capture.zx`）、对象 `.length` 字段改用 `.length.isPositive`（`resolve_reference.zx:31`）与可选整型 `.index.isNotNull && .index.isZero`（`lock_document/origin.zx:53`）等语义收口，对只读 `.bytes` 消费保持安全语义，安全裁剪 `39` 条未使用 `std:*` 导入并全量 `zxc fmt --write`。
4. **累计无告警验证与下波记账**：
    - 全仓底中层 **5 个包**（`packages/core/src` `257`、`packages/lint/src` `151`、`packages/genz/src` `5,082`、`packages/pkgs/src` `117`、`packages/cli/src` `1,543`）全部达成 `fmt --check` 退出码 `0` 与 `--max-lines 2000 --warn-shortcuts` **0 告警**；共裁剪 **`42`** 条多余 `std:*` 导入。
    - 同时记录待下波在开启默认硬门禁前修补的 lint 误报边界：`empty_check.zx` 对对象 `.length` 字段误报、以及 `zero_check.zx` 对可选整型 `T? == 0` 误报。

## 3. 验证与性能数据

| 检查项                 | 命令 / 工况                                                                                              | 实测结果                                                                                                              |
| :--------------------- | :------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------- |
| 5 包格式化与快捷属性   | `zxc fmt --check` + `zxc lint --max-lines 2000 --warn-shortcuts`                                         | **`core` 257、`lint` 151、`genz` 5,082、`pkgs` 117、`cli` 1,543 全部 `0` 告警**                                       |
| 构建与 Stage1 冒烟     | `w311-stage1` + `cli install` + `pkgs build`（`-Dstage0=w310-stage3`）；`smoke_stage1.py`                | **`wall=9.76s` / `max_rss=252MB` / `bin=11.38MB`**（`STAGE1_SMOKE=PASS`，`infer 4918ms / emit 3973ms / write 275ms`） |
| 6 清单所有权审计       | `ZXC_CHECK_OWNERSHIP=1`（`w311-stage1`：`main`, `execution`, `io`, `host`, `cli`, `pkgs`）               | **6/6 清单全部 `[ownership-audit] total=0`**                                                                          |
| 7 清单未引用检查       | `scripts/report_unreferenced.py --bin w311-stage1 --fail-on-findings`                                    | **`manifests=7 files=0 exports=0`**（`reachable=12459/12514`）                                                        |
| 编译器 & CLI 单测      | `packages/compiler` (`test-rx test`)；`packages/cli` (`test test-stores`)                                | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS`**                                                                          |
| `packages/test` & 仓规 | 19 套 `ReleaseSmall` + `test-arena`（`ReleaseSafe`）；`test_repo_rules.py`                               | **`20/20` 测试套件全绿**（含 `test-ergonomics` / `test-shortcut-lint`） · **`22/22` 仓规测试 OK**                     |
| 硬门禁审计             | `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                              |
