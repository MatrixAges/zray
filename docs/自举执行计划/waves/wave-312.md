# Wave 312：`Wave D2-b` `packages/compiler/src` 全包快捷属性迁移与 E5 排版

## 1. 目标与边界

- **前置依赖**：基于 Wave 310 晋升的 `w310-stage3`（SHA-256 `ebba8e0d3a0fffbf862a2a15333f4502592ea591db982bdb4a0d21f988568814`）及 Wave 311 已清零的 5 个底中层包（`core`/`lint`/`genz`/`pkgs`/`cli`），本波集中迁移编译器主包 `packages/compiler/src`（`5,357` 源文件）至零成本内建快捷属性与 E5 灵活换行，并清理失效的 `std:*` 导入。
- **严格约束**：保持 `.zig` 生产与测试零改动（`PROD_ZIG NET=0`）；`packages/test` 清查、lint 误报边界修复及 `zxc lint` 默认快捷属性硬门禁留待下波 `Wave D2-c` 独立收口并勾选 `Wave D2 [x]`。

## 2. 改动明细（2,711 文件，`PROD_ZIG NET=0`）

1. **先试点 `packages/compiler/src/{library,inputs,rx}`（`930` modified: `library 19` + `inputs 63` + `rx 848`）**：
    - 修复 `solve/object_step.zx:196`、`prepare/flow/layout.zx:81` 两处多行三元样式阻塞后执行多轮 AST 快捷属性迁移，手动消解 `28` 处 `.length == 1`（`.isSingle`）、`% 2 == 0` / `% 2 != 0`（`.isEven` / `.isOdd`）、`bytes.fromText(s).length`（`s.length`）、`?? ""`（`.orEmpty`）及 `loop_rows.zx:135` 链式 `[0]`（`.value`）。
    - 修正 `rx/syntax/format/decoded.zx` / `rx/syntax_adapter/materialize.zx` / `rx/path_segments/scan.zx` / `rx/dependency_graph/edge/resolve.zx` / `route/resolve.zx` 对象 `.length` 字段与 `apply_effect.rx` / `project.rx` / `references/member.zx` / `read_file.zx` 流敏感与 `try` 返回元组收口，首批编出 `w312-stage1` 并通过 `smoke_stage1.py`（`wall=11.11s / max_rss=250MB / bin=11.39MB`）。
2. **扩面 `packages/compiler/src/{backends,zx,verification}`（`1,781` modified: `backends 268` + `zx 1,414` + `verification 99`）**：
    - 修复 `zx/modules/project/execution/delivery/package.rx:90` 历史 4 项布尔表达式样式报错及 `resume.zx`/`consume.zx`/`program/function.zx`/`open_template.zx` 样式报错后扩面迁移全包，共修改 **`2,711`** 个源文件（`2,246 .zx + 465 .rx`，`0 .zig`），安全裁剪 **`106`** 条多余 `std:*` 导入并全量 `zxc fmt --write`。
    - 修正 `private_name.zx:10` `copy(private_prefix.bytes)` 所有权、表对象 `.length`（`lookup.rx`、`prefix.zx`、`resources/resolve.zx`、`scoped.zx`、`scope/check.zx`、`discovery/scan.zx`、`binding/initial.zx`）、可选整数 `.isNotNull && .isZero`（`extracting/planning/append.zx`、`lowering/result.zx`）、`.map(...).value` 显式零值类型与 `Row` 绑定（`native_initialize.zx`、`extracting/planning/initialize.zx`、`constants/initial.zx`、`initialize_functions.zx`、`native/types.zx`）、RX 条件表达式及流敏感收口（`body_exports/publish.rx`、`signatures/finish.rx`、`item.rx`、`target.rx`、`roots/select.rx`、`dependencies/check.rx`、`sorting.zx`、`members.zx`、`program.zx`、`parse_initial.zx`、`sequence_at.zx`）。
3. **全仓 6 包核心源码 100% 快捷属性清零**：
    - 全仓 `packages/{core,lint,genz,pkgs,cli,compiler}/src` 累计 **`12,507`** 个源文件全部达成 `fmt --check = 0` 且 `zxc lint --max-lines 2000 --warn-shortcuts` **0 告警**。

## 3. 验证与性能数据

| 检查项                 | 命令 / 工况                                                                                              | 实测结果                                                                                                               |
| :--------------------- | :------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------- |
| 6 包格式化与快捷属性   | `zxc fmt --check` + `zxc lint --max-lines 2000 --warn-shortcuts`                                         | **`core` 257、`lint` 151、`genz` 5,082、`pkgs` 117、`cli` 1,543、`compiler` 5,357 全部 `0` 告警（共 12,507 文件）**    |
| 构建与 Stage1 冒烟     | `w312-stage1` + `cli install` + `pkgs build`（`-Dstage0=w310-stage3`）；`smoke_stage1.py`                | **`wall=10.39s` / `max_rss=250MB` / `bin=11.39MB`**（`STAGE1_SMOKE=PASS`，`infer 5007ms / emit 4026ms / write 312ms`） |
| 6 清单所有权审计       | `ZXC_CHECK_OWNERSHIP=1`（`w312-stage1`：`main`, `execution`, `io`, `host`, `cli`, `pkgs`）               | **6/6 清单全部 `[ownership-audit] total=0`**                                                                           |
| 7 清单未引用检查       | `scripts/report_unreferenced.py --bin w312-stage1 --fail-on-findings`                                    | **`manifests=7 files=0 exports=0`**（`reachable=12459/12514`）                                                         |
| 编译器 & CLI 单测      | `packages/compiler`（`test-rx test`）；`packages/cli`（`test test-stores`）                              | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS`**                                                                           |
| `packages/test` & 仓规 | 19 套 `ReleaseSmall` + `test-arena`（`ReleaseSafe`）；`test_repo_rules.py`                               | **`20/20` 测试套件全绿** · **`22/22` 仓规测试 OK**                                                                     |
| 硬门禁审计             | `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`REPO_RULES=PASS` · `AUDIT=PASS`**（`PROD_ZIG NET=0`）                                                               |
