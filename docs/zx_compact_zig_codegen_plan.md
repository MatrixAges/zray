# zray 生成 Zig 代码九大冗余问题诊断与 Rspack 式极简代码生成执行方案（`CZ-1..6`）

> **目标读者**：`/goal` 主控与 `packages/genz` / `packages/compiler` 执行者
> **创建日期**：2026-12-24
> **状态**：已确认并登记排期（`CZ-1`、`CZ-2`、`CZ-5` 零语言依赖，紧随当前在途 `MVS` 里程碑后可与 `BS-1..2` 协同优先推进；`CZ-3`、`CZ-4` 与 `MVS-5/6`、`BS-1..3` 合流收口；全部与 `SH-*` 删 Zig 迁移波分离）
> **关联方案**：[终局自举任务清单](todos_self_hosted.md) · [构建速度五大瓶颈与增量/分片提速方案（`BS-1..6`）](zx_build_speed_architecture_plan.md) · [冷构建 < 10s 与双层原生后端方案](zx_cold_build_10s_simd_backend_plan.md) · [mut 可变值语义与统一 24B 布局方案](zx_mut_mutable_value_semantics_plan.md)

---

## 1. 实证盘点总览：为什么当前 `zxc` 生成的 `.zig` 臃肿且布满无效括号？

对编译器自举主清单 `main` 真实产出的 **`7,284` 个 `.zig` 文件（总计 `60.28 MB`、`1,289,558` 行）** 以及 `Blood as teacher` 基准套件导出的独立 `.zig` / `.abi.zig`（如 `alloc_churn_mixed.zig`、`blake3_16mb.zig`、`fails_propagate.zig`、`gzip_bench.zig`）做全量扫描与 `packages/genz/src/printer/` 源码对照后，查明现有生成器同时存在 **表层词法打印冗余** 与 **深层 AST 结构膨胀** 两大类共 **9 项具体缺陷（`G1`–`G9`）**：

| 问题编号 | 诊断出的具体问题                                                                                                                                                                        | `main`（`60.28 MB`）或基准实测规模                                                           | 核心病灶源码位置                                                                                        | 对齐解决阶段                        |
| :------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------ | :---------------------------------- |
| **`G1`** | **打印器无运算符优先级表，词法硬焊死括号**：`(a).b`、`(a)[i]`、`(p).*`、`(&x)`、`(try x)`、`(!x)`、`if ((a < b))`                                                                       | **`3,398,717` 个括号字符**（`3.24 MB`，占全文 **5.4%**，约 85%–90% 无效）                    | `genz/src/printer/text/token/const.zx`、`printer/expression/{binary,unary,control,catch}.zx`            | **`CZ-1`**                          |
| **`G2`** | **空转嵌套标签块与死二元组拆包 + 10 层 `else { if }` 金字塔**：`while` 内包 `_ = block_N: { ... break {}; }`、直通 `break :b1 b2:`、`(.{ val, {} }).@"0"`                               | **`133,494` 个 `block_N:` 标签块**；`copyBytesFixed` 缩进达 44 空格                          | `genz/src/ast/statements/`、`genz/src/analysis/{iteration,collections}/`、`printer/statement/branch.zx` | **`CZ-1` + `CZ-3`**                 |
| **`G3`** | **单次消费“击鼓传花”临时变量链**：`value_7 -> index_55_0 -> state.i`、`value_10 -> operand_53 -> state_52`、`const r = try f(); return r;`                                              | **`295,780` 个 `const operand_/value_/index_` 临时定义**                                     | `genz/src/analysis/expressions/`、`genz/src/ast/builder/commit/`                                        | **`CZ-3`**                          |
| **`G4`** | **同行三重类型声明、满屏冗余 `@as` 与 51B 浮点 `@bitCast` 套娃**：`const x: T = @as(T, T{ .i = @as(u64, 0) })`；`1.0` 打成 `@as(f64, @bitCast(@as(u64, ...)))`                          | **`189,760` 处 `@as(`**                                                                      | `genz/src/analysis/{construction,literals}/`、`printer/expression/literal.zx`                           | **`CZ-2`**                          |
| **`G5`** | **不看返回类型大小盲目展开 130B 错误返回标签块**：连 `!u64`/`!void` 小函数也每次展开 4 行 `zx_err_b_N: { var zx_err_N: @TypeOf(...) ... }`                                              | **`31,313` 处 `zx_err_b_*`**（约 **`4.07 MB`** 纯重复文本与局部 `var`）                      | `genz/src/printer/{error_return_frames.zx,expression/control.zx,statement/value.zx}`                    | **`CZ-2`**                          |
| **`G6`** | **循环与捕获死代码**：拼完立即 `_ = block_18` 丢弃的死捕获元组、在作用域内仍装箱元组在 `while (block_25)` 解包、每轮重赋不变指针 `source`、循环出口拼整结构 `operand_27` 只取 `.result` | 高频出现在所有含 `loop`/`.map` 的模块（如 `alloc_churn_mixed.zig`、`mod_0wicqegs.zig`）      | `genz/src/analysis/{capture,iteration,collections}/`                                                    | **`CZ-3`**                          |
| **`G7`** | **`.abi.zig` 未摇树裁剪不可达类型 + 纯值结构体三份重复定义 + 重复 `zx_shape_*` + 每入口重复粘贴运行时**：29 KB 基准拖带 116 KB `.abi.zig`                                               | `typ_14` + `val_*` + `viw_*` 三重重复；每入口重复 4 个 `zxArena*`；粘贴未用 `copyBytesFixed` | `genz/src/analysis/{abi,types,shape,arena_runtime,mem_runtime}/`                                        | **`CZ-4`**                          |
| **`G8`** | **双套视图/值包装转换与未用 `pub fn call` 转发壳**：密集 `.view()` 与 `.fromSlice(..., 0)` 来回包装，导出无人调用的 `call` 包装与 281B 桥接桩                                           | **`54,692` 次 `.view()`** + **`22,263` 次 `.fromSlice(`**                                    | `genz/src/analysis/{state,entry}/`、`compiler/src/backends/zig/function_units/`                         | **`CZ-4`**（合流 `MVS-5` + `BS-1`） |
| **`G9`** | **排版空白膨胀与冗长内部生成标识符**：非 `const` 语句间强插空行、深层 4 空格缩进、`zx_scratch_allocator`/`operand_123`/`function_33_value`                                              | **`327,213` 行空行 + `15.28 MB` 缩进空格**（纯空白占 **`27.4%`**，约 `16.5 MB`）             | `genz/src/printer/{block.zx,text/indent.zx,text/token/const.zx}`、`genz/src/analysis/names/`            | **`CZ-5`**                          |

---

## 2. 九大问题逐项源码证据与根因剖析

### 2.1 `G1`：打印器零优先级感知，把括号焊死在 Token 字符串常量中

在 [const.zx](../packages/genz/src/printer/text/token/const.zx)、[binary.zx](../packages/genz/src/printer/expression/binary.zx)、[unary.zx](../packages/genz/src/printer/expression/unary.zx)、[control.zx](../packages/genz/src/printer/expression/control.zx) 与 [catch.zx](../packages/genz/src/printer/expression/catch.zx) 中，打印器未维护父子表达式优先级，而是采取“一切节点自带括号”的死写法：

- `token_field = ")."` + `binary.zx:64`：任何字段访问 `a.b` 固定输出 `(a).b`，导致 `std.mem.Allocator` 变成 `((std).mem).Allocator`，`zx_abi.zx.Arena.init` 变成 `(((zx_abi).zx).Arena).init`；
- `token_index = ")["` + `token_dereference = ").*"`：`d[i..][0..16].*` 变成 `(((d)[i..])[0..16]).*`；
- `token_address_open = "(&"`、`token_try_open = "(try "`、`token_comptime_open = "(comptime "`、`token_not_open = "(!"`、`token_negate_open = "(-"`、`token_bit_not_open = "(~"`：导致 `const x = (try f(allocator, (&arg)));`；
- `binary.zx:42`、`control.zx:104`、`catch.zx:27,48`：所有二元运算、`if` 表达式与 `catch` 表达式无条件包外层 `(...)`，放入 `if (` / `while (` 后产生 `if ((a < b))`、`while (((state_52).i < value_1))`。

### 2.2 `G2`：空转标签块 `block_N`、死二元组包装与 10 层 `else { if }` 缩进金字塔

1. **空转块与直通块**：`while (...) { _ = block_60: { ... break :block_60 {}; }; }` 在天然块作用域内多套一层带空值丢弃的标签块；`break :block_62 block_61: { ... }` 产生无前置语句的空壳外层块。
2. **空 `void` 二元组拆包**：`mod_0wicqegs.zig:59-67` 发射 `(block_22: { ... break :block_22 @as(zx_abi.val_v2cls9j2, .{ block_21: { ... }, {} }); }).@"0"`——构造含 `{}` 的匿名二元组结构体再立刻取 `.@"0"` 丢弃 `{}`。
3. **未合并 `else if`**：[branch.zx](../packages/genz/src/printer/statement/branch.zx#L60-L78) 对 `else` 分支固定输出 `else {\n ... \n}`，致使 `fails_propagate.zig:119-182` 中 `copyBytesFixed` 的连续条件分支向右缩进 10 层（44 个前导空格）。

### 2.3 `G3`：单次使用的“击鼓传花”临时绑定链

求值下降器为每个子表达式机械分配局部 `const operand_N` / `value_N` / `index_N`，输出前无单次消费内联折叠：

```zig
const value_7: u64 = ((state_52).i + @as(u64, 1));
const index_55_0 = value_7;

(state_52).i = index_55_0;
```

以及 `const value_10 = ...; const operand_53 = value_10; var state_52 = operand_53;`、`const native_result = (try ...); return native_result;`。29.58 万个多余局部绑定既拉长生成源码，也显著放大下游 Zig AstGen/Sema 的局部符号表与 Debug 栈帧。

### 2.4 `G4`：同行三重类型重复、泛滥 `@as` 与 51 字节浮点 `@bitCast`

- 在目标类型已由左侧类型标注或外层结构体字段类型唯一确定的位置，仍重复发射 `const value_10: (zx_abi).val_5zcm3ix0 = @as((zx_abi).val_5zcm3ix0, (zx_abi).val_5zcm3ix0{ .i = @as(u64, 0), .ring = value_2, });`；
- [literal.zx](../packages/genz/src/printer/expression/literal.zx#L69-L73) 配合 `token_float_open` 将所有普通有限浮点数（如 `0.0`、`1.0`、`0.5`）统一打印为 `@as(f64, @bitCast(@as(u64, 4607182418800017408)))`（51 字节、3 层内建调用），未使用 Zig 原生精确位保真的十六进制浮点字面量（如 `0x1p0`）。

### 2.5 `G5`：不分返回类型大小盲目展开 31,313 处 `zx_err_b_N`

[error_return_frames.zx](../packages/genz/src/printer/error_return_frames.zx) 原为规避 Zig 0.17 在函数返回 `Error!超大结构体` 时直接返回编译期错误字面量会在 `__TEXT,__const` 物化全零大结构体常量的问题；但 [control.zx](../packages/genz/src/printer/expression/control.zx#L31) 与 [value.zx](../packages/genz/src/printer/statement/value.zx#L104) 未区分函数返回负载大小，导致连返回 `!u64`、`!bool`、`!void`、`![]const u8` 的全部越界/溢出检查点也无差别展开为 130 字节的 4 行带局部 `var` 标签块。

### 2.6 `G6`：循环与捕获降级中的死元组、每轮不变指针重赋与出口死拼装

1. **死捕获元组**：`alloc_churn_mixed.zig:174-179` 生成 `_ = block_18: { const operand_16 = value_1; const operand_17 = value_28; break :block_18 @as((zx_abi).val_btimf2o3, .{ operand_16, operand_17, }); };`——构造捕获元组后当场丢弃；第 `73-89` 行将本就在当前函数作用域内的只读 `in` 和 `value_1` 额外装箱进 `value_27`，再在 `while (block_25: ...)` 条件里每轮解包 `(value_27).@"0"`。
2. **循环不变指针每轮重赋与无意义解引用丢弃**：`mod_0wicqegs.zig:70-74` 在每轮循环体末尾发射 `.source = block_23: { _ = (&((state_9).source).*); break :block_23 (&(loop_seed_13).source); }`，反复重赋从未改变的 `*const` 捕获字段。
3. **循环出口整结构死拼装**：`mod_0wicqegs.zig:84-86` 发射 `const operand_27 = (zx_abi).val_le7cwbkt{ .index = (state_9).index, .result = (state_9).result, .source = ((state_9).source).*, }; break :block_28 (operand_27).result;`，解引用只读大源对象并拼装三字段结构体，仅为了下一行取 `.result`。

### 2.7 `G7` & `G8`：`.abi.zig` 未摇树裁剪、纯值结构体三重定义、重复 `zx_shape_*` 与运行时重复粘贴

1. **不可达类型污染 `.abi.zig`**：`alloc_churn_mixed.zig` 自身仅 `29 KB` 且纯标量/切片运算，其配套 `alloc_churn_mixed.zig.abi.zig` 却重达 **`116 KB`（`3,252` 行）**，塞满标准库内部未被引用的 `(zx).Vec(16, u8)` 结构体（`typ_12..typ_41`）。
2. **无切片纯值结构体的三重冗余声明**：同一纯值结构体同时生成 `pub const typ_14 = struct { ... };`、`pub const val_obzbdjd7 = struct { ... };` 与 `pub const viw_obzbdjd7 = val_obzbdjd7;` 三份顶层导出。
3. **重复形状常量与入口运行时粘贴**：`blake3_16mb.zig:15-19` 中 `zx_shape_0` 与 `zx_shape_2` 完全相同却重复声明；每个应用入口重复粘贴 `zxArenaAlloc/Resize/Remap/Free` 4 个虚表包装函数；独立产物在未调用固定字节拷贝时仍整段塞入 `copyBytesFixed`/`copyBytesLarge`；叠加 `G8` 的双套 `.view()`/`.fromSlice(..., 0)` 与未调用的 `pub fn call` 转发壳。

### 2.8 `G9`：排版空白占 27.4% 体积 + 内部标识符冗长，且缺 Rspack 式紧凑打印模式

[block.zx](../packages/genz/src/printer/block.zx#L39-L48) 在任意非连续 `Constant` 语句之间强制插入空行，`main` 仅空行就有 `327,213` 行、缩进空格达 `15.28 MB`。

---

## 3. Rspack 式极简 Zig 压缩实测结论与两条 Zig 专属词法铁律

使用真实生成产物 `alloc_churn_mixed.zig`（`29,028 B` / `721` 行）与 `gzip_bench.zig`（`1,488,162 B` / `11,853` 行）进行极简压缩与 `zig ast-check`（含词法、语法与 `AstGen -> ZIR`）实测，得到三条核心工程结论：

1. **可行性与体积收益已实证**：仅做表层去废括号、去空白、短局部变量名与收起 `zx_err_b_*`（尚未叠加 `G2/G3/G6/G7` 的深层 AST 折叠与 `.abi.zig` 摇树），`alloc_churn_mixed.zig` 即从 **`29,028 B` 降至 `14,150 B`（`-51.3%`，括号减少 `47.6%`）**，`zig ast-check` **`rc = 0` 零报错通过**；叠加 `CZ-3`/`CZ-4` 结构化简后，单文件与 `.abi.zig` 综合体积可缩减 **`70%–85%`**。
2. **必须编码进打印器的两条 Zig 词法硬约束（与 JS Minifier 的本质差异）**：
    - **铁律 1（二元运算符两侧空白必须严格对称）**：Zig 解析器强制检查二元运算符左右空白对称性（`error: binary operator '!=' has whitespace on one side, but not the other`）。在极简模式下，符号二元运算符（`+`、`-`、`*`、`/`、`%`、`+%`、`-%`、`*%`、`+|`、`-|`、`&`、`|`、`^`、`<<`、`>>`、`==`、`!=`、`<`、`>`、`<=`、`>=`）统一采用**两侧零空格**（如 `a+b`、`i<n`、`x!=0`；**唯一例外**：当右侧操作数以一元 `-` 或 `~` 开头如 `a - -b` 时，两侧必须同时各留 1 个空格防粘连），关键字二元运算符（`and`、`or`、`orelse`、`catch`）统一采用**两侧各 1 个空格**。
    - **铁律 2（极短标识符严禁碰撞 Zig 任意位宽原生类型名）**：在 Zig 中，`i0`..`i65535`、`u0`..`u65535`、`f16`/`f32`/`f64`/`f80`/`f128`、`isize`/`usize`、`bool`/`void`/`type`/`anyerror`/`noreturn`、`c_char`/`c_short`/`c_int`/`c_long`/`c_longlong`/`c_longdouble` 均为不可遮蔽的原生类型名（实测生成 `f32`/`f80`/`i1` 立即报 `error: name shadows primitive`）。因此极简模式短名生成器**首字符严禁使用 `i`、`u`、`f`、`c`**，固定采用安全短前缀族（局部变量 `v0, v1...`、操作数 `o0, o1...`、循环状态 `s0, s1...`、标签块 `l0, l1...`、内部函数 `q0, q1...`、下标/辅助 `k0, k1...`）。
3. **第一性原理性能分工（为何必须“AST 结构压缩 + 极简打印”双管齐下）**：
    - 11 轮 `zig ast-check` 实测显示：纯剥离空格/换行让 `1.49 MB` 文件体积降 `29%`，但 Zig 词法器扫空白极快（~3 GB/s），纯删空格仅提速 `~1%`（核心收益是省掉 `50%+` 磁盘写出字节、缓存体积与 `SimdBlake3` 哈希流量）；
    - **真正大幅降低下游 Zig Sema/ZIR/AIR 内存与 LLVM 编译耗时的，是同步削减 `13.3 万` 个 `block_N` 作用域、`29.5 万` 个单次 `operand_N` 局部符号、`18.9 万` 个 `@as` 节点、`3.1 万` 个 `zx_err_b_*` 块以及 `.abi.zig` 中 `80%+` 不可达死类型**——这恰如 Rspack/SWC 压缩器的 **`AST Compress（树化简）` + `Codegen Minify（极简打印）`** 双引擎配合。

---

## 4. 六阶段工程执行方案（`CZ-1`–`CZ-6`，全覆盖 `G1`–`G9`）

> **架构红线约束**：
>
> 1. **100% 结构化 AST 变换 + 统一 `printer` 输出**：严禁引入正则文本后处理、`RawCode` 或字符串拼接模板；全部化简均在 `packages/genz/src/ast/` 与 `packages/genz/src/printer/` 的结构化列上完成。
> 2. **100% 机器码与语义等价**：`CZ-1..5` 不得改变任何运行时求值顺序、溢出/越界错误语义或所有权释放时机。
> 3. **与删 Zig 自举波严格隔离**：作为独立代码生成质量与构建加速里程碑推进，先小切片实测再全仓放开。

```mermaid
flowchart LR
    G["genz 降级产出的原始结构化 Zig AST"] --> CZ3["CZ-3: AST 结构化简 Pass<br/>(单次临时变量内联 / 空 block_N 拍平 / 循环死元组与死重赋消除 -> 解 G2,G3,G6)"]
    CZ3 --> CZ2["CZ-2: 类型上下文消减<br/>(目标类型已知省 @as 用 .{...} / 有限浮点转 0x..p.. / <=16B 直发 return error -> 解 G4,G5)"]
    CZ2 --> CZ4["CZ-4: ABI 摇树与样板去重<br/>(.abi.zig 可达类型裁剪 / 纯值 typ=val=viw 合一 / shape 去重 / zxArena 外提 -> 解 G7,G8)"]
    CZ4 --> CZ1["CZ-1: 14 级 Zig 优先级表 + else-if 合并<br/>(按需最小括号 -> 解 G1,G2)"]
    CZ1 --> CZ5["CZ-5: 双密度输出引擎<br/>(默认 Compact 零缩进零空行单语句换行+安全短名 / Readable 排查态 -> 解 G9)"]
```

---

### 4.1 `CZ-1`：打印器 14 级 Zig 运算符优先级表与 `else if` 平铺（根治 `G1` + `G2` 分支金字塔）

- **目标文件**：`packages/genz/src/printer/model/{frame,token}.zx`、`packages/genz/src/printer/text/token/const.zx`、`packages/genz/src/printer/expression/{binary,unary,control,catch,sequence,record}.zx`、`packages/genz/src/printer/statement/{branch,loop}.zx`。
- **具体改造**：
    1. **剥离 Token 内置死括号**：将 `token_field` 从 `")."` 改为 `"."`、`token_index` 从 `")["` 改为 `"["`、`token_dereference` 从 `").*"` 改为 `".*"`、`token_address_open` 从 `"(&"` 改为 `"&"`、`token_try_open` 从 `"(try "` 改为 `"try "`、`token_comptime_open` 从 `"(comptime "` 改为 `"comptime "`、`token_not_open`/`negate_open`/`bit_not_open` 改为 `"!"`/`"-"`/`"~"`、`token_conditional_open` 改为 `"if ("`。
    2. **引入精确的 Zig 14 级优先级与结合性判定**：
        - 最高级 `Prec.Primary (14)`（标识符、字面量、`@builtin(...)`、`T{...}`、`.{...}`、`block: {...}`、`switch (...) {...}`）→ `Prec.Postfix (13)`（`.field`、`[idx]`、`[a..b]`、`.*`、`.?`、`(...)`）→ `Prec.Prefix (12)`（`!`、`-`、`~`、`&`、`try`、`comptime`、指针/切片类型前缀）→ `Prec.Multiply (11)`（`*`、`*%`、`/`、`%`）→ `Prec.Add (10)`（`+`、`+%`、`+|`、`-`、`-%`、`-|`）→ `Prec.BitShift (9)`（`<<`、`>>`）→ `Prec.Bitwise (8)`（`&`、`^`、`|`；注意 Zig 中不同位运算符混用不可省括号，同运算符链可省）→ `Prec.CatchOrelse (7)`（`catch`、`orelse`，右结合）→ `Prec.Compare (6)`（`==`、`!=`、`<`、`>`、`<=`、`>=`，**不可链式结合**，子项同为 `Compare` 必加括号）→ `Prec.LogicalAnd (5)`（`and`）→ `Prec.LogicalOr (4)`（`or`）→ `Prec.Conditional (3)`（`if (c) a else b`）→ `Prec.Root (0)`；
        - 在语句右侧（`= expr;`、`return expr;`、`break :l expr;`）、`if (expr)`、`while (expr)`、`for (expr)`、`switch (expr)`、函数实参 `f(expr)`、下标 `[expr]`、结构体字段 `.f = expr` 处统一将期望优先级重置为 `Prec.Root (0)`，彻底消灭 `if ((a < b))`、`((std).mem).Allocator`、`const x = (try f((&y)));`。
    3. **`else if` 平铺**：在 [branch.zx](../packages/genz/src/printer/statement/branch.zx) 中，当 `else` 分支无 `error_capture`、`branch_no_len == 1` 且唯一子语句为 `StatementsKind.Branch` 时，直接发射 `else if (...)` 而非嵌套 `else {\n    if (...) \n}`。
- **验收标准**：全仓生成 `.zig` `zig ast-check` 与全套测试 100% 通过，`main` 括号字符数从 `340 万` 压降至 **`<= 65 万`**（削减 **`>= 80%`**）。

---

### 4.2 `CZ-2`：错误返回块按需收敛、目标类型驱动省 `@as` 与十六进制浮点字面量（根治 `G4` + `G5`）

- **目标文件**：删除 `packages/genz/src/printer/error_return_frames.zx`，更新 `packages/genz/src/printer/{expression/control,expression/literal,statement/value}.zx`、`packages/genz/src/analysis/{arena_runtime,construction,literals}/`。
- **具体改造**：
    1. **清零 `31,313` 个内联 `zx_err_b_N` 标签块（`G5`）**：
        - 在共享运行时 `zx_abi.zx` 中提供唯一 1 行辅助：`pub inline fn err(comptime E: type, e: E) E { var v = e; _ = &v; return v; }`；
        - 函数返回成功负载尺寸 `<= 16 B`（标量、错误集、`void`、指针、单切片等寄存器返回类型）时，直接输出 **`return error.Foo;`**；仅当返回负载为 `> 16 B` 大聚合时输出 **`return zx_abi.zx.err(error.Foo);`**——既 100% 保住 `__TEXT,__const` 零大结构体常量膨胀，又将 `31,313` 处 130B 内联标签块彻底清零。
    2. **目标类型已知处消除冗余 `@as` 与三重类型写法（`G4`）**：
        - 当 `const`/`var` 声明已带显式类型 `T`、或表达式直接位于已知字段类型的具名结构体初始化器 `.field = expr` / 已知返回类型的 `return expr` 中时：
            - 将 `@as(T, T{ ... })` 与 `T{ ... }`（在已有 `: T` 标注时）统一化简为匿名结构体字面量 **`.{ ... }`**；
            - 将整数字面量上的 `@as(u64, 0)` / `@as(u32, 1)` 化简为裸字面量 `0` / `1`（严格保留无目标类型上下文、Peer Type 多分支推导、`@intCast`/`@trunc` 输入、`<<`/`>>` 右操作数位宽限定等确需 `@as` 的位点）。
    3. **有限浮点数改发精确十六进制字面量（`G4`）**：
        - 在 `printer/expression/literal.zx` 中，对有限非负零 IEEE-754 浮点数直接输出 Zig 十六进制科学计数法（如 `0.0`、`1.0` / `0x1.921fb54442d18p1`，100% 逐比特无损还原），仅对 `NaN`、`±Inf` 与 `-0.0` 保留紧凑 `@bitCast`，消除 51 字节三重套娃。
- **验收标准**：`main` 中 `zx_err_b_*` 降至 **`0`**，`@as(` 数量削减 **`>= 60%`**，浮点边界测试（含 `-0.0`/`NaN`/`Inf`/次正规数）100% 逐比特通过，`zxc-bootstrap` `__TEXT,__const` 段零膨胀回退。

---

### 4.3 `CZ-3`：结构化 AST 化简 Pass——单次临时绑定内联、空 `block_N` 拍平与循环死代码消除（根治 `G2` + `G3` + `G6`）

- **目标文件**：新建 `packages/genz/src/ast/simplify/`（接入 `ast/builder/commit/` 提交前流水线）、协同 `packages/genz/src/analysis/{capture,iteration,collections}/`。
- **具体改造（纯 AST 节点变换，零字符串操作）**：
    1. **单次消费临时常量安全内联（`G3`）**：
        - 在单块线性语句序列内统计合成 `Constant`（`operand_*`/`value_*`/`index_*`/`native_result`）的精确引用次数；
        - 若某合成常量仅被紧随其后的语句（或跨越纯只读无别名冲突表达式）消费 **恰好 1 次**，且不跨越可变写入/`try` 错误早退/`defer` 边界、亦非取地址 `&x` 的左值槽位，则直接将其右侧表达式 ID 替换进唯一消费位点并删除该 `Constant` 声明（自动把 `value_7 -> index_55_0 -> state.i` 三步合为 `state.i = state.i + 1;`，把 `const r = try f(); return r;` 合为 `return try f();`）。
    2. **空转标签块与空元二元组拍平（`G2`）**：
        - `block_A: { break :block_A expr; }`（单语句直返块）直接折叠为 `expr`；
        - `block_A: { ...; break :block_A block_B: { ... }; }` 合并标签消除多层嵌套跳板；
        - 位于语句位置的 `_ = block_N: { stmts...; break :block_N {}; };` 直接剥去标签与尾部 `break {}` 展开为普通语句序列（若外层已是 `while`/`if`/`fn` 块则零额外花括号）；
        - 在 `collections` 降级源头当二元组第二元为 `Unit`（`{}`）且未被消费时直接产出主值，消灭 `(.{ block_21, {} }).@"0"`。
    3. **循环与捕获死代码清扫（`G6`）**：
        - 删除无消费者的 `_ = block_N: { ... break @as(CaptureTuple, ...); };` 死捕获块；对当前函数栈帧可直接读取的只读局部变量直接引用，不再装箱进临时元组后在 `while (block_N: ...)` 每轮拆包；
        - 在循环状态结构中将全程不变的只读捕获（如 `source`）移出每轮重赋字段（消除 `block_23: { _ = &state.source.*; break &seed.source; }`）；
        - 循环出口仅投影实际被读取的状态字段（直接 `break state_9.result;`，消除为取单字段而解引用拼装整块 `operand_27` 的死构造）。
- **验收标准**：`main` 中 `block_N:` 数量削减 **`>= 65%`**，合成 `const operand_/value_/index_` 临时绑定削减 **`>= 55%`**，Debug 与 Release 构建测试 100% 等价且下游 `zig build-obj` Sema 内存与耗时净下降。

---

### 4.4 `CZ-4`：`.abi.zig` 可达类型摇树（Tree-Shaking）、纯值结构体三合一与样板外提（根治 `G7` + 协同 `G8`）

- **目标文件**：`packages/genz/src/analysis/{abi,types,shape,arena_runtime,mem_runtime}/`、`packages/compiler/src/backends/zig/{modules,library,function_units}/`。
- **具体改造**：
    1. **`.abi.zig` 与分片类型表精确摇树裁剪（对齐 Rspack Tree-Shaking）**：
        - 从当前编译产物（应用入口或分片导出函数集合）的实际生成 AST/签名类型引用出发做一次传递闭包标记，**严禁把未被引用的标准库内部 `Vec(16, u8)` 等死类型发射进 `.abi.zig`**（将 `alloc_churn_mixed.zig.abi.zig` 从 `116 KB` 压至 `< 5 KB`）。
    2. **无切片纯值结构体的 `typ_*` / `val_*` / `viw_*` 三合一**：
        - 对不含双表示容器字段的纯标量/SIMD 聚合类型（以及 `MVS-5` 落地后的全部单一所有者 24B 容器聚合类型），全局只发射 **1 个规范 `struct` 定义**，彻底消除 `typ_14` + `val_*` + `viw_* = val_*` 三重重复导出。
    3. **`zx_shape_*` 结构驻留去重与运行时按需引用**：
        - 对 `zx_shape_*` 元数据节点做哈希驻留去重（消除 `zx_shape_0` 与 `zx_shape_2` 重复定义）；
        - 将 `zxArenaAlloc/Resize/Remap/Free` 虚表统一收口至共享 `zx_abi.zx` 单次定义，停止在每个入口文件重复生成 4 个函数；在 `BS-1` 静态 `RtShard` 落地前，对 `zx.mem.copyBytesFixed/Large` 严格按实际符号可达性按需发射，绝不向无关模块粘贴几百行死代码；
        - 与 `MVS-5` 及 `BS-1` 合流裁剪无人调用的 `pub fn call` 入口包装与冗余 `.view()` / `.fromSlice(..., 0)`（`G8`）。
- **验收标准**：`alloc_churn_mixed`（`.zig` + `.abi.zig` 合计 `145 KB`）总生成体积降至 **`<= 12 KB`**（缩减 **`>= 90%`**），`blake3_16mb`（`59 KB`）降至 **`<= 6 KB`**。

---

### 4.5 `CZ-5`：Rspack 式双密度打印器（默认 `Compact` 极简态 + `Readable` 诊断态，根治 `G9`）

- **目标文件**：`packages/genz/src/printer/{block,member,render,text/indent,text/token/const}.zx`、`packages/genz/src/analysis/names/`、`packages/cli/src/cli/build/`。
- **具体改造**：
    1. **`PrintMode.Compact`（默认构建与自举输出模式，对齐 Rspack 极简打包）**：
        - **零空行 + 零前导缩进空格 + 单语句单换行**：彻底关闭 `block.zx` 语句间空行与 `indent.zx` 前导空格（在 `main` 上直接抹掉 **`16.5 MB`** 纯空白），但每条顶层/块内语句末尾保留 `1` 个 `\n`（以 `< 2%` 的换行字节代价，100% 保住 Zig 编译器与崩溃栈的精确语句级行号定位）；
        - **紧凑标点与对称运算符打印**：`:`、赋值 `=`、`,`、`;`、`{`、`}` 两侧零多余空格（如 `const v1:u64=256;`、`.{.i=0,.ring=v2}`）；严格执行 **§3 铁律 1**（符号二元运算符默认零空格 `a+b`/`i<n`，遇右侧负号/按位取反自动补对称单空格 `a - -b`，关键字运算符 `and`/`or`/`catch`/`orelse` 保持单空格）；
        - **安全极短内部名 Mangling（严格执行 §3 铁律 2）**：内部合成变量、标签、状态与私有编号函数统一使用短前缀 `v<N>`/`o<N>`/`s<N>`/`l<N>`/`q<N>`/`k<N>`/`za`/`zr`，由名称发射器静态断言**绝不产生 `i<digits>`、`u<digits>`、`f16..f128`、`c_*` 或任何 Zig 保留字/原生类型名**；公开导出符号与用户定义结构体字段名保持原样不变。
    2. **`PrintMode.Readable`（人工检视模式，如 `--emit-zig` / 基准 `inspect` 诊断）**：
        - 保留 4 空格缩进与标准运算符空格，同时完整继承 `CZ-1..4` 的零废括号、零空转块、零击鼓传花临时变量与 `.{ ... }` 干净字面量，输出接近高质量手写原生 Zig 的可读代码。
- **验收标准**：`Compact` 与 `Readable` 模式下全仓 6 清单与 `packages/test` 编译通过，去除行号调试表后产出的机器码 `.text` 与运行校验和 **100% 一致**。

---

### 4.6 `CZ-6`：端到端体积、编译耗时与等价性闭环验收

- **综合量化达标线**：
    1. **体积指标**：编译器自举 `main` 生成 `.zig` 总字节数从 `60.28 MB` 压降至 **`<= 18 MB`**（净减 **`>= 70%`**）；代表性独立基准（`alloc_churn_mixed`、`blake3_16mb`、`fails_propagate`）`.zig + .abi.zig` 总字节数净减 **`>= 75%`**；
    2. **构建性能指标**：与 `BS-1..3` 叠加验证，`smoke_stage1.py` 中 `emit + write` 耗时、`.zig-cache` 磁盘占用及下游 `zig build-obj` 前端解析/Sema 内存峰值显著下降，无任何退化；
    3. **正确性铁律**：三阶段自编译不动点（`stage1 == stage2 == stage3` 逐字节一致）、`Blood as teacher` 41+5 基准套件校验和 100% 一致、全仓 `packages/test` 零回归。
