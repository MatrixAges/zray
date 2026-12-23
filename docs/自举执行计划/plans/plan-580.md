# Plan 580: `EX-3` `multiline-binary-expression` 与 `expression-list` Lint 规则、全仓存量清理与文档同步

> 模式：`--diagnosis-gate`（纯 `packages/lint` 规则落地、全仓存量折行二元表达式清理与文档同步，零新增 `.zig`、零新语法、免重编 `stage0`，已由 `w579-stage3` 解锁 `const expression` 列表语法）  
> 基线：`22242fe7f`，pinned `stage0`：`.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap`（`14.28 MB`，SHA-256 `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`）  
> 方案依据：[docs/zx_expression_list_and_match_lint_plan.md](../../zx_expression_list_and_match_lint_plan.md) Part A（§1.5、`EX-3`）。

## 共享辅助与唯一归属清单（`AR-31`）

| 归属目录 / 文件集合                                                                                                                                            | 唯一归属轨道                                | 职责边界                                                                                                                                                                                                                                                                                                                                            |
| :------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/lint/src/condition`, `packages/lint/src/syntax/style`                                                                                                | **Track 580A (`EX-3` Lint 规则实现)**       | 在 `condition/{check,const}.zx` 与 `syntax/style/{model,expression}.zx` 落地 `expression-list` 约束（90 列单行 bullet、禁嵌套含条件/表达式互嵌、至少 2 项禁单条退化、兼顾右结合 `coalesce` 脊柱）；在 `syntax/style/shortcut/{multiline_binary.zx,check_node.zx,const.zx}` 落地 `multiline-binary-expression`（跳过两侧括号精确判定运算符跨行折行） |
| `packages/test/tests/ergonomics/expression_list_test.zig`, `packages/test/tests/ergonomics/shortcut_lint_test.zig`                                             | **Track 580B (`EX-3` 正反例测试)**          | 补齐 `expression-list`（单条退化、嵌套/互嵌、多行项、超 90 列、3 项 `coalesce` 右脊柱校验、合法 ≤90 列长路径放行）与 `multiline-binary-expression`（15 类运算符折行命中、括号与多行子调用零误报、`&&`/`                                                                                                                                             |     | `/`==` 豁免）测试 |
| `rules/代码规范.md`, `docs/zx_design_doc.md`, `rules/RX开发约定.md`, `SKILL.md`, `packages/test/tests/ergonomics/doc_examples_drift_test.ts`                   | **Track 580C (`EX-3` 规范与文档同步)**      | 同步补齐 `const expression` 列表语法、15 个原语、结合性、90 列单行/禁嵌套/至少 2 项与 `multiline-binary-expression` 规范及可运行独立正/反例，保持 `doc_examples_drift_test.ts` 全绿（严禁重建 `packages/skills/`）                                                                                                                                  |
| Phase B 按实测 `zxc lint` 命中清单划分的严格互斥包轨道（`cli+core+lint`、`std`、`compiler/src/zx`、`compiler/src/{rx,backends,library,verification}`、`genz`） | **Track 580D–580H（全仓存量二元折行清理）** | 将全仓 `packages/*/src` 中全部命中 `multiline-binary-expression` 的存量二元折行改写为 `const expression` 列表 `( - a\n - add b )` 或具名 `const`，逐包 `zxc format --write` 与 `zxc lint` 归零                                                                                                                                                      |

## 严格互斥并发轨道与待办清单

### Phase A：规则实现、测试与文档同步（3 轨并行）

#### Track 580A：落地 `expression-list` 与 `multiline-binary-expression` 规则

- **OWNS**: `packages/lint/src/condition`, `packages/lint/src/syntax/style`
- [x] 在 `packages/lint/src/condition/{check,const}.zx` 与 `packages/lint/src/syntax/style/{model,expression}.zx` 实现 `expression-list` 自身约束（每项单行且整行宽度 ≤ 90 列、禁止表达式列表与条件列表相互嵌套、禁止单条退化列表 `( - x )`、正确沿左结合算术/位运算与右结合 `coalesce` 脊柱遍历全部项）
- [x] 新增 `packages/lint/src/syntax/style/shortcut/multiline_binary.zx` 并接入 `check_node.zx` 与 `const.zx`：对普通中缀算术/回绕饱和/位运算/空合并二元表达式精确检查两侧括号之间是否存在换行，报 `error[shortcut]` 引导改写为表达式列表或具名 `const`，零误报多行函数调用/括号化表达式列表/逻辑比较运算符

#### Track 580B：补齐正反例单元测试

- **OWNS**: `packages/test/tests/ergonomics/expression_list_test.zig`, `packages/test/tests/ergonomics/shortcut_lint_test.zig`
- [x] 在 `expression_list_test.zig` 增补 `expression-list` 结构约束正反例（单条退化、表达式/条件互嵌、多行 bullet、>90 列、≤90 列长成员放行、3 项 `coalesce` 尾项违规检出）
- [x] 在 `shortcut_lint_test.zig` 增补 `multiline-binary-expression` 正反例（算术/回绕饱和/位运算/空合并跨行命中；单行、表达式列表、`a + foo(\n...)`、`foo(\n...) + 1`、`( - a - add b ) + 1`、`&&`/`||`/`==` 零误报）

#### Track 580C：文档与示例防漂移同步

- **OWNS**: `rules/代码规范.md`, `docs/zx_design_doc.md`, `rules/RX开发约定.md`, `SKILL.md`, `packages/test/tests/ergonomics/doc_examples_drift_test.ts`
- [x] 同步更新 `rules/代码规范.md`、`docs/zx_design_doc.md`、`rules/RX开发约定.md`、`SKILL.md` 及 `doc_examples_drift_test.ts` 中 `const expression` 列表与 `multiline-binary-expression` 规范及示例（`doc_examples_drift_test.ts` 70+2 全绿）

### Phase B：诊断优先级微调 + 全仓 242 文件 524 处存量二元折行 6 轨并行清理

- [x] **Track 580D** (`packages/cli/src`, `packages/core/src`, `packages/lint/src`)：在 `expression.zx` 补充多行项内嵌套列表检测确保间接嵌套与条件/表达式互嵌优先报 `"cannot be nested"`；清理 `cli`(4f/5h) + `core`(1f/1h) + `lint`(9f/16h) 共 14 文件 22 处存量至 `zxc lint` 0 报错
- [x] **Track 580E** (`packages/std/src`)：清理 `packages/std/src` 42 文件 188 处存量至 `zxc lint` 0 报错
- [x] **Track 580F** (`packages/compiler/src/zx/frontend`, `packages/compiler/src/zx/analysis`, `packages/compiler/src/zx/ir`)：清理 34 文件 65 处存量至 `zxc lint` 0 报错
- [x] **Track 580G** (`packages/compiler/src/zx/modules`, `packages/compiler/src/zx/ownership`, `packages/compiler/src/backends`, `packages/compiler/src/rx`, `packages/compiler/src/verification`)：清理 36 文件 63 处存量至 `zxc lint` 0 报错
- [x] **Track 580H** (`packages/genz/src/analysis/{store,types,uniqueness,sorting,state,tasks}`, `packages/genz/src/ast`)：清理 60 文件 100 处存量至 `zxc lint` 0 报错
- [x] **Track 580I** (`packages/genz/src/analysis/{allocator,arena_runtime,bounds,collections,comparison,entry,expressions,functions,gateway,growth,host,imports,inline,ir,iteration,loop_copy,map_runtime,module,object_update,parallel_map_runtime,shape,simd}`)：清理 56 文件 81 处存量至 `zxc lint` 0 报错

## 主控串行验收清单（`EX-3`）

- [x] 编译 `packages/cli` (`ReleaseSafe`, `-Dstage0=w579-stage3`) 与 `packages/compiler` / `packages/cli` 单测、`test-expression-list`、`test-shortcut-lint`、`test-dx123` 全绿
- [x] 运行全仓 `zxc lint`（0 报错）、`doc_examples_drift_test.ts`、`pnpm run test:rules`、`pnpm run format:check`、`check_repo_rules.py --report-unreferenced-bin "$S3"` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin "$S3"` 全绿
- [x] 勾选 `[x] EX-3` 与父项 `[x] EX-1..3`，更新 `wave-580.md` 与 `HANDOFF.md`，提交推送
