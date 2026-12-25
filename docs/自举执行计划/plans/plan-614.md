# Plan 614: `CZ-3` 死捕获配对/借用字段弃置消除 + `CZ-4` 纯值 `typ/val/viw` 别名合并与 `vector_runtime` IR 按需裁剪

- 对应任务：`docs/todos_self_hosted.md` 中的 `CZ-3`（配对无用捕获元组定义与 `_ = @as(...)` / `_ = &state_N.field.*;` 死弃置消除，顺势拍平 `block_N:` 包装与循环初始 `var state_N: T = .{ ... }` 内联）与 `CZ-4`（无切片纯值/ABI 一致结构体 `val_* = typ_*` 与 `viw_* = typ_*` 别名去重、IR 驱动 `vector_runtime` 按需裁剪及 `mem_runtime` 清理）。
- 基准守线：Pinned `stage0` = `.zig-cache/verification-tmp/w613-stage3/bin/zxc-bootstrap`（`17,598,528 B` / `16.78 MB`, 3× 空载 `smoke_stage1.py` `avg = 10.39s` / `266.3 MB` RSS，`main/part_{0..3}/functions.zig` `440,670 L` / `27,863,372 B`，`ebN = 0`，`@as( = 51,624`，`block_N: = 22,171`，`discard_as = 1,299`，`_ = &state_N.field.*; = 4,256`，`blake3_16mb` `abi.zig = 21,587 B`，`alloc_churn_mixed` `abi.zig = 48,431 B`）。

## 并发轨道与 `--owns` 分工

### Track 614-A（`CZ-3` 死捕获配对消除 + 借用字段弃置折叠 + 回归单测）

- `--owns`：`packages/genz/src/printer/simplify`、`packages/genz/src/printer/statement/value.zx`、`packages/test/tests/midend/cz1_compact_codegen_test.zig`
- [x] 将 `packages/genz/src/printer/simplify/{model.zx,scan_function.zx}` 中的布尔 `used_outside_discard: Set<string>` 替换为频次计数 `outside_discard_uses: Map<string, u32>`（在 `stmts.tags[s.stmt] != S.Discard` 时对每处 `E.Identifier` 累加计数）
- [x] 在 `packages/genz/src/printer/simplify/flatten.zx` 与 `packages/genz/src/printer/statement/value.zx` 放行 `E.Unit`/`E.Tuple`（含 `@as(..., tuple)`）形态 `S.Discard` 块拍平与表达式重写；升级 `packages/genz/src/printer/simplify/dead_discard.zx` 与 `block_plan.zx` 以安全覆盖三类死弃置：（1）直接死捕获元组（解包非 `S.Discard` 包装如 `E.Block`/`E.Field` 时校验 `outside_discard_uses > tuple_count`）；（2）单次引用合成 `S.Constant` 配对死捕获元组及拍平后内层 `operand_N` 元素定义（按引用计数一并列入 `def_indices` 并与弃置语句一同省略，保持 `s.barrier` 与 `s.eager_active` 使前置 `value_N` 直接内联入 `var state_M: T`）；（3）借用字段弃置折叠（仅限 `E.AddressOf(E.Dereference(...))` 穿透 `Dereference`/`Field` 到达外层已用根标识时省略 `_ = &state_N.field.*;`，联动 `block.zx` 拍平 `block_N:` 包装；绝不省略裸 `&local_var`）
- [x] 在 `packages/test/tests/midend/cz1_compact_codegen_test.zig` 强化既有死捕获测试并追加非返回 `const out = loop(...)`、未用捕获安全反例、大结构借用字段无 `_ = &state_` / `.field = block_` 测试，以及纯值/切片 `val_* = typ_*` / `viw_* = typ_*` 与无 SIMD `std:bytes` 省略 `pub const vec` 的验证用例（不删改/放宽任何既有断言）

### Track 614-B（`CZ-4` 纯值 `typ/val/viw` 别名合并 + IR 驱动 `vector_runtime` 按需裁剪 + `mem_runtime` 清理）

- `--owns`：`packages/genz/src/analysis/types/state`、`packages/genz/src/analysis/vector_runtime`、`packages/genz/src/analysis/types/definitions/vector.rx`、`packages/genz/src/analysis/mem_runtime/program_needs_mem.zx`、`packages/genz/src/analysis/types/definitions/mem.rx`
- [x] 在 `packages/genz/src/analysis/types/state/{model.zx,plan.zx,construct/step.zx,construct/selected.zx}` 引入保守自底向上不动点判定 `val_aliases_abi` 与 `view_aliases_abi`：排除自定义布局标签（`c_abi`/`align`）及 `listViewDiffers`，对纯值结构体/元组发射别名 `pub const val_X = typ_Y;`（免重复 `struct` 定义与多余字段记录），对字段布局与 `typ` 一致且需容量层的聚合类型发射 `pub const viw_X = typ_Y;`
- [x] 在 `packages/genz/src/analysis/vector_runtime/program_has_vectors.zx` 与 `packages/genz/src/analysis/types/definitions/vector.rx` 加入局部结构化 `VectorScan` 扫描 `types`/`body_expressions`/`body_symbols`/`functions`/`function_symbols`，仅当可达符号/表达式实际使用 `Kind.Vector` 时才发射 `zx.vec`
- [x] 清理 `packages/genz/src/analysis/mem_runtime/program_needs_mem.zx` 与 `packages/genz/src/analysis/types/definitions/mem.rx`：修复 `possibleStringCase` 按 `kind/first` 判字符串，收窄 `GrowthScan` 为仅含 `body_expressions` 与 `functions`

## 主控验证与收口清单

- [x] 回收 2 路 Codex 子代理并核验严格 `--owns`；构建 `w614-stage1` 并实测 `main/part_{0..3}/functions.zig`（`discard_as`、`borrow_discard`、`block_N:` 显著骤降：`discard_as` `1,299 -> 22`、`borrow_discard` `4,256 -> 0`、`block_N:` `22,171 -> 17,997`）及 `blake3_16mb`（`21,467 B`，`pub const vec` 省略） / `alloc_churn_mixed`（`47,422 B`，Map 字符串相等合法使用 `Vec<u8, 16>`，`val_aliases=14, viw_aliases=13`） `abi.zig` 进一步瘦身
- [x] 分批跑通全部 Tier 1 测试（含 `test-ownership-contracts`、`test-state` 与 `test-standard-resources` 单跑）、根构建、`compiler -p0 & test`、`pkgs`、`cli test`、`format:check`、`test:rules`（58/58）及 `--report-unreferenced-bin`（0 违例）
- [x] 仅 1 次 `w614-stage2 -> w614-stage3` 逐字节收敛、3× 严格空载 `smoke_stage1.py`（`10.42s / 10.45s / 10.42s`，avg `10.43s` / `268.7 MB` RSS，`ast_check=PASS`）、清理并固定 `w614-stage3`、`audit_wave.py --wave-gate` 通过并全量提交推送
