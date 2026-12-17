# Wave 498：ZX 正式位运算、回绕/饱和算术与 `number` SWAR/Eisel-Lemire 试点（`SJ-1`）

**结论**：对照 [plan-498.md](../plans/plan-498.md) 全链路落地 `SJ-1` 语言特性与标准库宽乘/位读取原语，反汇编实测全部新运算符 1:1 降级为单条 ARM64 指令，纯 ZX SWAR/Clinger/Eisel-Lemire JSON `number` 试点实现 IEEE-754 逐位一致且全部测试与仓规全绿（非删 Zig 诊断波，维持 `w497-stage3` 固定 `stage0`）。

- **指标**：`w498-stage1` 产物 `12.09 MB`（`12,672,304 B`，`STAGE1_SMOKE=PASS wall=10.90s max_rss=336MB`）；`compiler` 单测 `386/386`、`test-bitwise-wrapping` + `test-expression-runtime`/`test-ergonomics`/`test-standard-json` `35/35`、`test:rules` `49/49`、`zxc format --check`/`lint` `101` 文件全绿；`bench-sj1-number-pilot` 吞吐 `PILOT_MB_S=378.79` vs `REF_MB_S=831.27`（`RATIO=0.456`，`29.96 ns/op` vs `13.65 ns/op`）；`audit_wave --diagnosis-gate` `AUDIT=PASS POW=EXEMPT(diagnosis)`、`REPO_RULES=PASS`。
- **Core 与 Frontend**：补齐 `expression_table` 编解码与 `syntax.zig` 优先级表；词法/语法支持 `&`/`|`/`^`/`~`/`<<`/`>>`/`+%`/`-%`/`*%`/`-|`、循环复合赋值、`pending_greater` 拆分嵌套泛型 `>>`，并按 Test262 规则拦截无括号混用算术/逻辑运算符。
- **Analyzer 与 Genz**：支持移位右操作数任意无符号整数、`.bitReverse` 与与 `std:integer` 对齐的常量折叠；`genz` 通过结构化 AST/printer 输出 `@truncate` 移位掩码、`@bitReverse` 与原生运算符，零模板、零 `RawCode`。
- **Lint / Stdlib 与试点**：更新 `lint` 布局、`>>` 泛型配对与 `widen`；在 `std:integer`、`std:float`、`std:bytes` 新增 `mulWide64`/`Wide64`、`fromBits` 与 `readU32LeOrZero`/`readU64LeOrZero`；落地 `sj1_number_pilot` 并以 `otool -tV` 实证零编译器降级开销。
- **Diff 摘要**：`98` tracked files changed (`+1,228 / -156`) + `12` new files（含 `sj1_number_pilot`、`bitwise_wrapping` 测试套、`shift.zx` 及文档/报告），零越界新增、零保护目录改动。
