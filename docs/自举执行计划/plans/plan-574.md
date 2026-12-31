# Plan 574: `match` 表达式 Lint 规范（`ML-1..2`）与格式化器短容器自动折叠修复（`FM-1..2`）

> 模式：`--diagnosis-gate`（纯格式化器与 Lint 工具链规则里程碑，零新语法、免 `stage0`、零 Zig 自举业务迁出混编）  
> 基线：`132bc2c7a`，pinned `stage0`：`.zig-cache/verification-tmp/w573-stage3/bin/zxc-bootstrap`（`14.30 MB`）  
> 设计依据：[zx_expression_list_and_match_lint_plan.md](../../zx_expression_list_and_match_lint_plan.md) Part B（`ML-1..2`）与 Part C（`FM-1..2`），严格遵守单一事实源（规则全部落在 `packages/lint/src/` 并经 `zxc` 本体运行）。

## 共享辅助与唯一归属清单（`AR-31`）

| 共享模块 / 辅助                                                                                  | 唯一归属轨道   | 消费方与约束                                                                                                                                                                                                   |
| :----------------------------------------------------------------------------------------------- | :------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/lint/src/syntax/style/shortcut/match_redundant.zx`                                     | **Track 574A** | 接入 `syntax/style/shortcut/check_node.zx`，拦截 `match value { value == true => ... }`、`value == expr`、`value != expr` 与冗余 `value => ...`，严禁自动改写                                                  |
| `packages/lint/src/semantic/shortcut/match_subject.zx`                                           | **Track 574A** | 接入 `semantic/shortcut/collect.zx`，检出 `>= 2` 分支同纯主体等值 `match { value == a => ... }` 且严格校验主体类型为 `Scalar`/`Enumeration`/`ErrorSet`/`TaggedUnion`（排除 `u8[]`/`T?`/`Object`/`Tuple` 误报） |
| `packages/lint/src/layout/{scan,forced_wrap,measure,should_wrap,breaks,edits}.zx` 短容器折叠引擎 | **Track 574B** | 自底向上识别真实必多行子节点，为 0–3 项 90 列内无注释无必多行子节点的 `[...]`、`fn(...)`、`{ ... }` 自动发射单行折叠编辑并处理尾逗号与内侧空格，同时保持单项多行紧贴与 `zxc format` 幂等                       |

## 严格互斥并发轨道与待办清单

### Track 574A：`ML-1` `match-redundant-subject-compare` 与 `match-prefer-subject` 规则及测试

- **OWNS**: `packages/lint/src/syntax/style/shortcut`, `packages/lint/src/semantic/shortcut`, `packages/test/tests/ergonomics/shortcut_lint_test.zig`
- [x] 在 `packages/lint/src/syntax/style/shortcut/` 新增 `match_redundant.zx` 并接入 `check_node.zx`：拦截带主体 `match value { ... }` 中分支模式顶层出现 `value == true`/`true == value`/`value == false`/`false == value`/`value == expr`/`expr == value`/`value != expr`/`expr != value` 或直接重复 `value => ...`（按 AST 结构等价比较，非简单字符串碰撞）
- [x] 在 `packages/lint/src/semantic/shortcut/` 新增 `match_subject.zx` 并接入 `collect.zx`：检出无主体 `match { ... }` 中 `>= 2` 个非默认分支全部为同一纯主体 `S` 的等值比较（`S == a` 或 `a == S`，排除含 `&&`/`||`/`!=`/大小比较/区间/非纯调用），且经 `expr_types`/`type_kinds` 严格校验 `S` 属于 `Scalar`/`Enumeration`/`ErrorSet`/`TaggedUnion`（豁免 `u8[]`/`T?`/`Object`/`Tuple`/`Capability`）
- [x] 在 `packages/test/tests/ergonomics/shortcut_lint_test.zig` 补齐正反例测试（19/19 PASS）

### Track 574B：`FM-1` 格式化器短容器自动折叠修复与测试

- **OWNS**: `packages/lint/src/layout`, `packages/test/tests/formatting/zx/imports/cli_cases.ts`, `packages/test/tests/formatting/zx/imports/cli_test.ts`
- [x] 改造 `packages/lint/src/layout/scan.zx` 与 `forced_wrap.zx`：自底向上区分真实必须多行的子结构（块结构、`enum`、bullet `multiline`、注释、多行字符串/模板、无逗号换行字段、`>= 4` 项容器、超 90 列子容器）与输入源码残留的 `token.newline`，解除已折行短容器自我锁死
- [x] 改造 `packages/lint/src/layout/{measure,should_wrap,breaks,edits,suffixes}.zx`：对 0–3 项短容器发射单行折叠编辑并处理尾逗号与单项多行紧贴（67/67 `test-zx-import-order` PASS）
- [x] 修复全仓试跑暴露的 `layout/gap.zx` + `scan.zx` 折叠空格边界（泛型 `<...>`、可选后缀 `?`、一元 `-`/`+`、`,` 前零空格）与 `suffixes.zx`/`should_wrap.zx`/`breaks.zx`（函数签名 `: ReturnType {` 尾宽计入与单元素对象数组 `[{ ... }]` 紧贴），补齐回归用例（`test-zx-import-order` 105/105 PASS）

### Phase 2（并发互斥轨道）：`ML-2` 存量 `match` 清理、文档同步与 `FM-2` 全仓短容器折叠

- [x] Track `ML-2a`（`packages/cli/src`, `packages/core/src`, `packages/std/src`）：清理全部 7 处存量同主体等值条件式 `match`（保留 4 处 `Optional` 主体）
- [x] Track `ML-2b`（`packages/compiler/src`, `packages/genz/src`）：清理全部 21 处存量同主体等值条件式 `match`
- [x] Track `Docs`（`rules/代码规范.md`, `docs/zx_design_doc.md`, `rules/RX开发约定.md`, `SKILL.md`, `packages/test/tests/ergonomics/doc_examples_drift_test.ts`）：同步规范文档与漂移测试（移除已废弃路径 `packages/skills/rx/编码约定.md`，落点统一改至 `rules/RX开发约定.md`）
- [x] 重编 `packages/cli` 后运行 `zxc format --write` 批量折叠全仓滞留的短容器并验证 `zxc format --check` 1 遍 100% 幂等与零空格/签名损坏

## 主控串行验收清单

- [x] 重编 `packages/cli` (`ReleaseSafe`, `-Dstage0="$S3"`)，跑通 `compiler test` (395/395)、`cli test`、`test-shortcut-lint` (19/19)、`test-zx-import-order` (105/105)、`test-rx-formatting`、`test-configuration-formatting` (142/142)、`test-semantic-lint` 与 `doc_examples_drift_test.ts` (24 正 + 2 反)
- [x] 全仓 `zxc format --check`、`zxc lint`、`test_repo_rules.py` (33/33)、`check_repo_rules.py --report-unreferenced-bin "$S3"` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin "$S3"` 全绿
