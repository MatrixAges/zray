# Plan 546：`M6` 高频迁移人体工学语言特性里程碑（`M6-1..5`）

> **类型**：纯语言特性里程碑（`--diagnosis-gate`，零 Zig → RX/ZX 业务迁移；合并 `M6-1`、`M6-2`、`M6-3`、`M6-4`、`M6-5` 一次集中验证、晋升 `stage0` 并提交，严禁拆小碎步）。
> **对应清单**：[todos_self_hosted.md](../../todos_self_hosted.md) `M6`（[zx_missing_features_proposal.md](../../zx_missing_features_proposal.md#m6高频迁移人体工学小特性保持已确认修正精确实现路径)）。
> **并行策略**：`CODEX_DELEGATION=off`，经内置 `invoke_subagent(TypeName="self", Model="inherit", Workspace="inherit")` 派发 3 路严格互斥 `--owns` 并行实施，子代理严禁运行 `zig build` 或无路径 `zxc format --write`，全部构建与测试由主控经 `run_bounded.py` 串行验收。

---

## 锁定跨轨共享契约（`UnaryOperator` 末尾追加 7 项，总计 `51`，零 `stage0` 破坏 / 零 `ir_version` 变更）

在 `packages/core/interfaces/memory/function_descriptors.d.zx`、`packages/core/src/expression_table/{model.zig,decode/unary_operator.zx,encode/unary_operator.zx}` 与 `packages/core/src/ir.zig` 末尾按精确顺序追加：

- `44`: `IntToF32` / `int_to_f32`（`M6-4`：6 种整数 `.toF32 -> f32`）
- `45`: `IntTryU64` / `int_try_u64`（`M6-4`：`i32`/`i64` `.tryU64 -> u64?`）
- `46`: `IntTryI32` / `int_try_i32`（`M6-4`：`u32`/`u64`/`i64` `.tryI32 -> i32?`）
- `47`: `IntTryI64` / `int_try_i64`（`M6-4`：`u64` `.tryI64 -> i64?`）
- `48`: `IntTrunc` / `int_trunc`（`M6-4`：更宽整数 `.truncU8/16/32 -> u8/u16/u32`，目标类型由表达式 `type_id` 携带，有符号输入先 `@bitCast` 为同宽无符号再 `@truncate`）
- `49`: `FloatTryInt` / `float_try_int`（`M6-4`：`f32`/`f64` `.try{U8,U16,U32,U64,I32,I64} -> T?`，精确 2 的幂次范围检查 + Zig 0.17 `@trunc`，无符号要求 `v >= 0.0 && trunc(v) < 2^N`，有符号要求 `-2^(N-1) <= trunc(v) < 2^(N-1)`）
- `50`: `Throw` / `throw`（`M6-1`：`loop`/`walk` 表达式级 `Throw`/`noreturn`，`lhs` 为 `Kind.ErrorSet` 表达式，`type_id` 为目标具体类型；严禁混入 `cursor` 与 `draft`/`requires`/`ensures`）

---

## 轨道划分（严格互斥 `--owns`）

### 轨 1（`core` 共享枚举 + `M6-1` 编译器/Lint/测试 + `M6-2` 全链路）

- **OWNS**：
    - `packages/core/interfaces/memory/function_descriptors.d.zx`
    - `packages/core/src/ir.zig`
    - `packages/core/src/ast.zig`
    - `packages/core/src/expression_table/{model.zig,decode/unary_operator.zx,encode/unary_operator.zx}`
    - `packages/core/src/error_effects/expression/intrinsic.zx`
    - `packages/compiler/src/zx/ir/canonical/expressions/validation/payloads.zx`
    - `packages/compiler/src/zx/ir/canonical/expressions/rules/unary_builtin.zx`
    - `packages/compiler/src/zx/ir/canonical/contracts/predicate.zx`
    - `packages/compiler/src/zx/analysis/analyzer/contracts/predicate/check.zx`
    - `packages/compiler/src/zx/frontend/parser/`（`expressions/*`, `body/grammar/{update,value}.zx`, `program/private/{parse_one,parse_params}.zx`）
    - `packages/compiler/src/zx/frontend/syntax/program/view/expression.zx`
    - `packages/compiler/src/zx/analysis/analyzer/statements/traversal/raise_error.zx`
    - `packages/compiler/src/zx/analysis/analyzer/module/privates/{resolve.zx,walk_expr.zx}`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/coerce.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/{dispatch.zx,conditional.zx,scopes/,walk/,cursor/,matching/,imported/enter/enter.zx}`
    - `packages/compiler/src/rx/analysis/{inference/expr/leaf/leaf_prepare.zx,state_hooks/push_expr_children.zx,store/access/paths.zx,value_rules/admit.zx}`
    - `packages/lint/src/{policy/expression.zx,syntax/expression_shape.zx,syntax/style/children.zx,semantic/generator/source/direct_children.zx}`
    - `packages/test/tests/language/statements/throw/`
    - `packages/test/tests/language/walk_test.zig`
    - `packages/test/tests/language/private_functions_test.zig`
- **待办任务**：
    - [x] 在 `packages/core` 与 `canonical/expressions/{validation/payloads.zx,rules/unary_builtin.zx}` 落地上述全部 7 项 `UnaryOperator`（`44..50`）编码/解码/校验规则，并在 `core/error_effects/expression/intrinsic.zx` 补齐 `UnaryOperator.Throw` 错误集传播
    - [x] `M6-1`：落地 `ExprKind.Throw` 解析、`ast.zig`/`view/expression.zx` 与 4 处 `lint/src` 子节点遍历；打通 `loop` `next:`/`return:` 与 `walk` `step:`（含守卫 `if (cond) { throw ... }`、分支后类型窄化 `assume`、`match`/`?:`/`??` `noreturn` 对等类型回填），同时严格保持 `cursor`、`draft`、契约与 RX 表达式拒绝 `throw`
    - [x] `M6-2`：放开 0 参数私有纯函数（移除 `parse_one.zx:88` 与 `privates/resolve.zx:173` `c_extern` 限制，并在 `imported/enter/enter.zx:202` 收紧 0 参数本地私有函数严格 0 实参调用检查）
    - [x] 更新 `statements/throw/rejection_test.zig`（`loop`/`walk` 转正例执行与零泄漏测试，保留 `cursor` 拒绝）、`walk_test.zig` 与 `private_functions_test.zig`（补全 0 参数正反例与 `zxc format`/`lint` 校验）

### 轨 2（`M6-3`：双词法器 + `zsimd` 参考词法器 + 字符串 `\xNN`/`\0` 与 `InvalidUtf8` 保护 + `0b`/`0o` 字面量与测试）

- **OWNS**：
    - `packages/compiler/src/zx/frontend/lexer/`（状态机与 SIMD `compaction/` 全量）
    - `packages/compiler/src/zx/frontend/string_literal/`
    - `packages/compiler/src/zx/frontend/char_literal/decode.zx`
    - `packages/compiler/src/zx/frontend/resources/references.zx`
    - `packages/compiler/src/zx/frontend/syntax/program/order/selection.zx`
    - `packages/compiler/src/zx/analysis/integer/parse.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/string.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/selection/keys.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/templates/next.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/numbers/`
    - `packages/compiler/src/zx/analysis/semantic/resolving/select.zx`
    - `packages/compiler/src/rx/analysis/inference/scalar/literal.zx`
    - `skills/simd-toolchain-benchmark/zsimd/src/lexer.zig`
    - `packages/compiler/tests/language/lexical_test.zig`
    - `packages/compiler/tests/style/format_test.zig`
    - `packages/test/src/{generate_numeric_boundaries.ts,generate_string_lexical.ts}`
    - `packages/test/tests/language/lexical/{numeric/boundaries.jsonl,string/cases.jsonl}`
    - `packages/test/tests/language/literals_patterns_test.zig`
    - `packages/test/tests/lexer/parity_test.zig`
- **待办任务**：
    - [x] 同步 3 处词法器（状态机、`compaction` 含 `scan_tokens.zx:355` `tryFastDecimal` / `scan_literal.zx` / `scan_string.zx`、`zsimd/src/lexer.zig`）支持 `0b`/`0B`/`0o`/`0O`、`"\0"`（JS 严格模式：禁止 `\0` 后紧跟 ASCII 数字）、`"\xNN"`（2 位十六进制、转义起点 span）与 `'\0'`
    - [x] `string_literal/decoded_bytes.zx` 补齐 `'0' => 0`（及 `char_literal/decode.zx`），`string_literal/decode.zx` 改返回 `string?` 捕获 `error.InvalidUtf8`，并同步保护全部 5 处调用点（`expressions/string.zx` + `templates/next.zx`、`selection/keys.zx`、`semantic/resolving/select.zx`、`syntax/program/order/selection.zx`、`resources/references.zx`）杜绝非法 UTF-8 崩溃
    - [x] `integer/parse.zx`、`numbers/{classify,decode,exact/check}.zx` 与 `rx/analysis/inference/scalar/literal.zx` 支持 `0b`/`0o` 整数与精确浮点字面量转换
    - [x] 更新既有 `numeric/boundaries.jsonl`、`string/cases.jsonl`（同步生成脚本）并补全 `lexical_test.zig`、`format_test.zig`、`literals_patterns_test.zig` 与 `lexer/parity_test.zig` 回归测试

### 轨 3（`M6-4` + `M6-5` 编译器前端 + `packages/genz` 全套 `M6-1`/`M6-4`/`M6-5` 降级与测试）

- **OWNS**：
    - `packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/{const.zx,index.zx,scalar_builtin.zx,float_builtin.zx}`
    - `packages/compiler/src/rx/analysis/inference/fields/builtin_scalar.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/operators/{binary.zx,comparable.zx}`
    - `packages/compiler/src/zx/ir/canonical/expressions/rules/{operators.zx,comparable.zx}`
    - `packages/compiler/src/zx/analysis/constants/scalar/binary.zx`
    - `packages/genz/src/analysis/expressions/evaluate/{operator.zx,builtin_unary_result.zx,float_try_int.zx,unary_result.zx,value.zx,throw_result.zx,buffered.rx}`
    - `packages/genz/src/analysis/iteration/{evaluation/select.zx,deferred/allowed.zx}`
    - `packages/genz/src/analysis/uniqueness/function/levels/visit/resolve.zx`
    - `packages/genz/src/analysis/inline/plan.zx`
    - `packages/genz/src/analysis/operators/classify.zx`
    - `packages/genz/src/analysis/comparison/equality/compare.zx`
    - `packages/genz/src/analysis/mem_runtime/eql.zx`
    - `packages/test/tests/ergonomics/builtin_properties_test.zig`
- **待办任务**：
    - [x] `M6-4` 前端与 `genz`：补齐 `<整数>.toF32`、`.tryU64`/`.tryI32`/`.tryI64`、`.truncU8`/`.truncU16`/`.truncU32` 与 `<浮点>.try{U8,U16,U32,U64,I32,I64}`（同步 RX `builtin_scalar.zx`），在 `genz` 新增 `float_try_int.zx`（单次求值 + 精确 2 幂边界 + Zig 0.17 `@trunc`）并接入 `operator.zx` / `builtin_unary_result.zx`
    - [x] `M6-5` 全链路：在 `operators/{binary,comparable}.zx`、`canonical/expressions/rules/{operators,comparable}.zx`、`constants/scalar/binary.zx`（防常量列表折叠误判为 `true`）、`genz/operators/classify.zx`、`comparison/equality/compare.zx` 与 `mem_runtime/eql.zx`（兼容 `zx.Slice(u8)` `.view()` 与 `[]const u8` 零拷贝比较）打通 `u8[] == u8[]` / `!=` 及 `u8[]?`
    - [x] `M6-1` `genz` 降级与分析保护：新增 `expressions/evaluate/throw_result.zx`（运行时冷分支 `var cond = true; _ = &cond; if (cond) { @branchHint(.cold); return/break capture; } break :blk @as(T, undefined)`，兼容 Zig 0.17 全部表达式上下文与 `try` 捕获），接入 `unary_result.zx`（ABI）、`value.zx`（Layout）与 `select.zx`/`buffered.rx`（Buffered）；更新 `uniqueness/.../resolve.zx`（`Knowledge.All` 防污染 `appendAssumeCapacity`）、`iteration/deferred/allowed.zx`（`false`）与 `inline/plan.zx`（`has_error`）
    - [x] 在 `packages/test/tests/ergonomics/builtin_properties_test.zig` 补齐 `M6-4` 全部整数/浮点转换正反例（含边界、`NaN`/`±Inf`、单次求值、RX 推断）与 `M6-5` 字节切片等值比较正反例（含 `Array.withCapacity` 状态态 `zx.Slice(u8)`、`u8[]?`、`u8[][].includes`、RX 表达式及常量列表拒绝）

---

## 串行构建与验收清单（主控执行）

- [x] 三阶段自编译冷构建（`stage1 == stage2 == stage3` 逐字节一致），晋升 `w546-stage3`
- [x] 刷新 `packages/cli`（`zxc`，`-j2 --max-rss-mb 6144`）
- [x] 跑通定向与核心回归套件（`test-throw`、`test-walk`、`test-private-functions`、`test-compaction-lexer`、`test-ergonomics`、`test-literals-patterns`、`test-generators-cursor`、`test-frontend(language/lexical)`、`compiler` `lexical_test` / `format_test` / `checkAllAllocationFailures`、`test-dx123`、`test-dx46`、`test-fs3a`、`test-state`、`test-ownership-contracts`、`test-loop-string-copy`、`doc_examples_drift_test`）
- [x] 独立隔离 `smoke_stage1.py --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0`
- [x] `node scripts/format.mjs --check`、`zxc lint`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin ...` 全绿
- [x] 勾选 `docs/todos_self_hosted.md` `M6`、更新 `wave-546.md` 与 `HANDOFF.md`，全量 `git add -A` 提交并推送
