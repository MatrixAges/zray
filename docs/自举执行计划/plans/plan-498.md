# 独立待办计划：Formal Bitwise, Wrapping/Saturating Arithmetic, Wide-Mul/Float/LE Primitives & Pure-ZX SWAR/Eisel-Lemire `number` Pilot (`SJ-1`)

> **对应定位**：`SJ-1`（zray 正式语言能力补充 + 纯 ZX SWAR/Eisel-Lemire `number` 试点，依 `AGENTS.md` 与 `docs/zx_simd_json_plan.md` §2.1 & §5 走 `--diagnosis-gate`，禁模板、禁 `RawCode`、禁 JSON 专用编译器特判）。
> **当前引导器**：`.zig-cache/verification-tmp/w497-stage3/bin/zxc-bootstrap`（`12.05 MB`）；注意 `packages/core`/`packages/compiler`/`packages/genz`/`packages/lint` 由 `w497-stage3`（`stage0`）编译，内部严禁使用本波新增运算符语法。
> **计划调整记录（实证反馈驱动）**：
>
> - `w498-stage1` 首次编译即通过（`12.09 MB`、`wall=10.90s`、`max_rss=336 MB`），修复 `payloads.zx` 操作符上界校验后 `test-bitwise-wrapping`（含逐位 IEEE-754 精度校验）100% 通过。
> - `bench-sj1-number-pilot` 首轮实测 `PILOT_MB_S=396.74` vs `REF_MB_S=1231.22`（`RATIO=0.322`），经 `otool -tV` 反汇编验证所有 `SJ-1` 新增运算符（`&`/`|`/`^`/`~`/`<<`/`>>`/`+%`/`-%`/`*%`、`.bitReverse`、`mulWide64`、`fromBits`、`readU32LeOrZero`/`readU64LeOrZero`）均 1:1 降级为单条 ARM64 指令、编译器零降级缺陷；随后的 `w498_pilot_opt` 内联快路径将吞吐提升至 `PILOT_MB_S=378.79` vs `REF_MB_S=831.27`（`RATIO=0.456`，`PILOT_NS_OP=29.96` vs `REF_NS_OP=13.65`）且 IEEE-754 逐位与 `std.fmt.parseFloat`/`zsimdjson` 完全一致。
>   **执行原则**：执行过程中如遇阻塞或实测反馈，须先更新本计划再调整执行，严禁先写完代码后补计划；所有 worker 严禁运行 `zig build` 或使用 worktree。

---

## 模块清单与并发轨道

### Round 1（5 条互不重叠 `--owns` 并发轨道）

- [x] **Track A（`w498_core`）：Core ASCII 常量与 IR 操作符定义**
    - `--owns packages/core/src/ascii/const.zx --owns packages/core/interfaces/memory/function_descriptors.d.zx --owns packages/core/src/expression_table/model.zig --owns packages/core/src/expression_table/decode/binary_operator.zx --owns packages/core/src/expression_table/encode/binary_operator.zx --owns packages/core/src/expression_table/decode/unary_operator.zx --owns packages/core/src/expression_table/encode/unary_operator.zx --owns packages/core/src/syntax.zig`
    - 补齐 `ascii_caret`/`ascii_tilde`、`UnaryOperator.{BitNot,IntBitReverse}`、`BinaryOperator.{BitAnd,BitOr,BitXor,ShiftLeft,ShiftRight,WrapAdd,WrapSub,WrapMul,SatSub}`、IR 编解码映射与 `syntax.zig` 运算符表。

- [x] **Track B（`w498_frontend`）：词法/语法解析、嵌套泛型 `>>`、`~` 一元与循环复合赋值、RX/验证/硬件兜底**
    - `--owns packages/compiler/src/zx/frontend/lexer --owns packages/compiler/src/zx/frontend/parser --owns packages/compiler/src/rx/analysis/condition/walk.zx --owns packages/compiler/src/rx/analysis/inference/expr/operator.zx --owns packages/compiler/src/rx/analysis/inference/scalar/classify.zx --owns packages/compiler/src/verification/scalar/family.zx --owns packages/compiler/src/backends/hardware/construction/lower/binary.zx`
    - 词法识别 `^`、`~`、`<<`、`>>`、`+%`、`-%`、`*%`、`-|`；类型解析与泛型实参扫描安全拆分嵌套 `>>`（不破坏 `Map<string, Map<string, u64>>`）；表达式解析实现位运算优先级与禁用无括号混用算术/`&&`/`||`/`??`；支持 `~expr` 与循环复合赋值 `&=`, `|=`, `^=`, `<<=`, `>>=`, `+%=`, `-%=`, `*%=`, `-|=`；RX/验证/硬件后端显式拒收或安全分类新操作符。

- [x] **Track C（`w498_analyzer`）：ZX 类型分析、Canonical IR 校验与常量折叠**
    - `--owns packages/compiler/src/zx/analysis/analyzer/expressions --owns packages/compiler/src/zx/analysis/constants --owns packages/compiler/src/zx/ir/canonical/expressions/rules`
    - 检查 `~` 与所有位/回绕/饱和运算的整数类型边界；移位右操作数允许任意无符号整数（不强制左操作数宽度互推）；新增 `.bitReverse`（全无符号整数 `u8`/`u16`/`u32`/`u64`）；Canonical IR 与 `constants/scalar/{unary,integer}.zx`（仅用 `stage0` 兼容写法与 `std:integer`）完整对齐。

- [x] **Track D（`w498_genz`）：Genz 结构化 AST、移位掩码降级与文本输出**
    - `--owns packages/genz/src/node.zig --owns packages/genz/src/ast/rows --owns packages/genz/src/analysis/operators --owns packages/genz/src/analysis/expressions/evaluate/unary_result.zx --owns packages/genz/src/analysis/expressions/evaluate/builtin_unary_result.zx --owns packages/genz/src/printer`
    - `node.zig` 与 `expressions.d.zx` 同序追加 `BitNot`/`bit_not`、`ShiftRight`/`BitAnd`/`BitOr`/`BitXor`/`WrapAdd`/`WrapSub`/`WrapMul`/`SaturatingSubtract`、`BitReverse`/`Truncate` 与 `U3`/`U4`/`U5`/`U6`；`shift.zx` 生成 `@as(uN, @truncate(rhs))` 结构化节点；`printer` 输出对应 Zig token 与内建名（零模板、`Zero RawCode`）。

- [x] **Track E（`w498_lint_std`）：Lint/格式化规则与 `std:integer` / `std:float` / `std:bytes` 原语**
    - `--owns packages/lint/src/layout --owns packages/lint/src/semantic/widen --owns packages/std/interfaces/integer.d.zx --owns packages/std/src/integer.zig --owns packages/std/interfaces/float.d.zx --owns packages/std/src/float.zig --owns packages/std/interfaces/bytes.d.zx --owns packages/std/src/bytes.zig --owns packages/std/src/bytes/reader.zig`
    - 更新格式化优先级、嵌套泛型 `>>` 配对与复合赋值/`~` 间距，并补全 `semantic/widen` 新算术与位运算识别；在 `std:integer` 新增 `Wide64` 与 `mulWide64`，在 `std:float` 新增 `fromBits`，在 `std:bytes` 新增无错快速读取 `readU32LeOrZero` / `readU64LeOrZero`（保留既有抛错接口不变）。

### Round 2（主控串行构建 + `w498_tests` 并发补齐测试与 `SJ-1` 试点 + 收口验收）

- [x] **M1：主控串行构建 `w498-stage1`、编译器单测、CLI 重编与 `smoke_stage1.py` 验证**
- [x] **Track F（`w498_tests`）：正反例全套测试、格式化幂等测试与纯 ZX SWAR/Clinger/Eisel-Lemire `number` 试点**
    - `--owns packages/test/build/bitwise_wrapping.zig --owns packages/test/build.zig --owns packages/test/tests/expressions/bitwise_wrapping_test.zig --owns packages/test/tests/expressions/sj1_number_pilot`
    - 覆盖全运算符运行时 + 编译期常量折叠、嵌套泛型 `>>`、负例混用报错、格式化幂等，并完成纯 ZX SWAR + Clinger + Eisel-Lemire JSON `number` 试点（对照 `std.fmt.parseFloat` / `zsimdjson/src/number.zig` 逐位精度与 ReleaseFast 吞吐实测）。
- [x] **M2：主控运行定向测试套件、`zxc format`/`zxc lint`/`--report-unreferenced`、`--diagnosis-gate`、`REPO_RULES`、更新文档并全量提交推送**
