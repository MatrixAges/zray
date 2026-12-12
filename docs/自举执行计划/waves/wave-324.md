# Wave 324：Part C2-b `u8` ASCII 字节魔数语义门禁、全仓字符字面量迁移与分散常量清理

## 1. 目标与边界

- **前置依赖**：Wave 323 已落地 `b"..."` 默认硬门禁并清零全仓 `"..." .bytes` 与 `fromText(...)`。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C2.2 / §C2.3（`todos_self_hosted.md` 第 154 行子项），新增 `u8` ASCII 字节魔数语义 lint 规则并在 6 清单普查确认零误报后，通过先试点后扩面的 span 结构化改写（零正则）将全仓可打印 ASCII `u8` 比较/`switch`/`match` 魔数及 `cli`/`pkgs` 分散 ASCII 常量替换为字符字面量与包含式区间 `'0'..'9'`。
- **范围约束**：严格限定仅拦截 `u8` 比较（`==`/`!=`/`<`/`<=`/`>`/`>=`）、`switch` `case` 与 `u8` 主体 `match` 中十进制字面量 `32..126`；含 `1..31`（非 `{9,10,13}`）操作码分支的二进制解码器（如 `decode_expr_kind.zx`）自动跳过；`PROD_ZIG` 仅增 `shared_generation.zig` 普查复用参数且单文件远低于 50 行上限；复用 `w314-stage3` 执行 Tier 1 快验。

## 2. 改动明细（`packages/` 共 113 个文件，`+926/-567` 行，新增 1 个规则文件，`MAX_SINGLE <= 50`）

1. **`byte_magic.zx` 语义 lint 规则与 `ZXC_REPORT_SEMANTIC_SHORTCUTS` 普查（`packages/lint/`、`packages/cli/`、`packages/compiler/build/`、`packages/test/`）**：
    - 新增 [byte_magic.zx](../../../packages/lint/src/semantic/shortcut/byte_magic.zx) 并接入 [model.zx](../../../packages/lint/src/semantic/shortcut/model.zx)（新增 `control_case_values: u32?[]`）与 [collect.zx](../../../packages/lint/src/semantic/shortcut/collect.zx)：拦截两侧同为 `type_id_u8` 的二元比较、`switch (b)` `control_case_values` 与 `u8` 主体 `ExpressionKind.Match` 中十进制字面量 `32..126`，并在 `collectMatch` 中前置过滤含 `1..31`（排除 `\t`/`\n`/`\r`）二进制操作码分支的编码/解码表（精准放行 `decode_expr_kind.zx`）。
    - 将 `control: zx.ir.ControlTable` 透传至 [source.zig](../../../packages/lint/src/source.zig)、[shortcuts.zig](../../../packages/cli/src/cli/shortcuts.zig) 与 [loop_copy.zig](../../../packages/cli/src/cli/loop_copy.zig)；重构 [shared_generation.zig](../../../packages/compiler/build/shared_generation.zig) 为共享 `reportLintCensus(..., CensusKind)`，同时支持 `ZXC_REPORT_REDUNDANT_WIDEN` 与 `ZXC_REPORT_SEMANTIC_SHORTCUTS`（单 Zig 文件净变 `+7` 行）。
    - 在 [shortcut_lint_test.zig](../../../packages/test/tests/ergonomics/shortcut_lint_test.zig) 新增 `C2 semantic lint flags u8 ASCII byte magic numbers...`（覆盖比较/`switch`/`match` 正例 5 项及字符字面量、非打印 `\n`/DEL、`u64`、命名常量与二进制 `0/1/32` 操作码表负例，`8/8` 通过）。
2. **6 清单普查、试点（`cli` + `pkgs`）与全仓扩面（`compiler` + `lint`）**：
    - 6 清单全量普查共定位 `99` 个纯字符处理文件 `605` 处魔数站点（`cli` `28` 文件 `161` 处、`compiler` `64` 文件 `411` 处含 `digit.zx` `10` 处、`lint` `7` 文件 `33` 处、`genz`/`core`/`pkgs` `0` 处，`UNRESOLVED=[]`）。
    - **试点（`packages/cli/src` + `packages/pkgs/src`）**：按普查精确 span 改写 `cli` 全部 `28` 文件 `161` 处；同步清理 `packages/cli/src/cli/rx/checking/const.zx`（移除 `ascii_dot`，消费方 `call_member.zx` 改用 `'.'`）与 `packages/pkgs/src/version/const.zx`（移除 `ascii_upper_x`/`ascii_caret`/`ascii_tilde`，消费方 `component.zx`/`operator.zx`/`specifier.zx` 改用 `'X'`/`'^'`/`'~'`），重建并通过 `test test-stores`。
    - **扩面（`packages/compiler/src` + `packages/lint/src`）**：将 [digit.zx](../../../packages/compiler/src/zx/analysis/integer/digit.zx) `case 48..57` 升级为 `'0'..'9' => in - '0'`，其余 `compiler` + `lint` `70` 个文件 `434` 处通过精确 span 全部转为字符字面量并全量通过 `zxc fmt --write` 与 `zxc lint --max-lines 2000`。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                  |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w324-stage1`）      | `scripts/smoke_stage1.py --bin w324-stage1`                                                                                     | **`wall=11.18s` / `max_rss=245MB` / `bin=11.38MB`**（`infer 4714ms / emit 4006ms / write 287ms`，`9344` 模块，`STAGE1_SMOKE=PASS`）                       |
| 6 清单字节魔数清零 + 所有权审计   | `w324-stage1` + `ZXC_REPORT_SEMANTIC_SHORTCUTS` + `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）   | **6/6 清单全部 `ASCII byte magic=0` 且 `exit=0, [ownership-audit] total=0`**                                                                              |
| 7 清单未引用检查（`w324-stage1`） | `scripts/report_unreferenced.py --bin w324-stage1 --fail-on-findings`                                                           | **`manifests=7 files=0 exports=0`**（`reachable=11945/12000`）                                                                                            |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（`test-arena ReleaseSafe` + `test-verification` + Batch 1/2 `ReleaseSmall`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**（`MAX_SINGLE` 远低于 `50`）                                                                             |
