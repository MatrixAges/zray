# 编译期强类型零拷贝 JSON 直解/直编、不外逃短拼接栈缓冲与 Map 16B Umbra 键槽位方案（`JU-1..4`）

> **定位**：在不改变 zray 对外 `string` **16 字节零拷贝只读切片（`{ ptr, len }` / `[]const u8`）** ABI、不引入用户泛型 `<T>` 调用语法或 `@derive` 宏、不增加任何运行时库的前提下，吸收 Blood“让最简单写法天然命中最高速零分配路径”的设计精髓，一次性落地三项正交协同能力：
>
> 1. **`std:json` 按目标类型编译期单遍零拷贝直解与直编（`json.decode` / `json.tryDecode` / `json.encode` / `json.encodePretty`）**：严格参照 Blood `std/meta/json/onepass.blood` 与 `std/meta/json.blood`，由 `genz` 生成**零回退声明序小端整字异或前缀直匹 + 乱序按字节长度 `switch (len)` 跳表分桶与桶内小端字掩码直匹 + 64 槽位拆箱单 `u64` 位图 + 同类型解码臂合并**，并叠加 zray 任意长度无转义字符串 100% 零拷贝切片优势（**绝对禁止做成运行时 `FieldMatcher` 字段枚举扫描或逐个 `if (eql(key, ...))` 线性判断**）；
> 2. **通用模板/字符串拼接去中间化与局部不逃逸 `[128]u8` 栈上小缓冲快路径**：统一做空字面段裁剪、单段直通、2 位查表（`digits2`）高速十进制整数格式化，并对经逃逸分析确认不逃出当前函数帧的短拼接（`<= 128 B`）直接在栈上缓冲完成，彻底避开 `std.mem.concat` 虚表分配；
> 3. **`Map<string, V>` / `Set<string>` 内部键槽位 16 字节前缀内联（Umbra / German String）**：保持对外 `string` 16B 切片零改动，在 `map_runtime` 内部 `Entry.key` 采用 16B `UmbraStr`（`len: u32` + `4B 前缀` + `8B 内联尾字节或外部指针`），实现 `<= 12 B` 短键全内联零指针追逐与 `<State>` 跨纪元晋升零字符串拷贝、`> 12 B` 长键单条 64 位寄存器比较（长度 + 4B 前缀）直接淘汰 >99% 哈希冲突。
>
> **排期阶段**：`JU-1..4`（置顶优先：紧随当前在途未提交任务完成后独立推进，与性能回退修复和 `SH-*` 删 Zig 自举迁移波严格分离；`JU-3` 晋升新 `stage0` 前自举源码严禁使用 `json.decode` / `json.encode` 新接口；同步替代并收口原 `BT-14`）。

---

## 1. 架构背景与核心定案

### 1.1 为什么对外 `string` 坚持 16B 零拷贝切片，而拒绝全局 24B SSO？

对比 Rust `String`（24B 堆拥有，GH Archive 137,019 条事件触发 `411,075` 次堆分配）、Blood `str`（24B 值拥有，`<= 23 B` 内联拷贝、`> 23 B` 仍逐条堆分配，触发 `1,679` 次堆分配）与 zray `string`（16B `{ ptr, len }` 只读切片 + 作用域 Arena）：

1. **结构体紧凑度高 33%**：三字符串字段结构体 `Event { id: string, type: string, created_at: string }` 在 zray 中仅 `48 B`（24B SSO 则膨胀至 `72 B`，13.7 万元素数组多占 `3.3 MB` 内存并降低 L1/L2 缓存行密度）。
2. **全链路读写与 SIMD 零分支**：16B 切片取 `.length`、`.bytes`、`.slice()`、`.trimmed` 与喂入 SIMD 向量扫描均直接读取 `{ ptr, len }` 两个寄存器；全局 24B SSO 则迫使每次读取字符串指针与长度前都执行一次内联/堆指针 tag 位分支判断，且按值传参时无法稳定取址。
3. **长短通吃的真零拷贝**：真实业务高频出现的 UUID（`36 B`）、Git SHA-1（`40 B`）、SHA-256 hex（`64 B`）、长事件名（如 `"PullRequestReviewCommentEvent"` `29 B`）、文件路径与 URL 全都超过 `23 B`，在 24B SSO 下仍会退化为逐条堆分配 + 逐条释放；而在 zray 16B 切片模型下，任意长度的无转义字符串均可直接零拷贝借用原输入缓冲区（**0 次堆分配、0 次字节拷贝**）。

因此，最优架构不是把全局 `string` 退化为 24B SSO，而是**保住对外 16B 零拷贝切片底座**，同时补齐以下三块真正决定“最简代码路径”体验与缓存局部性的拼图：

- **读文本（反序列化）**：用编译期按目标类型展开的单遍零拷贝 `json.decode` 消灭 `json.parse` 的中间 `JsonValue` DOM 树；
- **造短文本（局部模板/拼接）**：用不外逃栈上 `[128]u8` 小缓冲 + 2 位查表整型格式化消灭局部短字符串拼接的内存池分配；
- **存键查表（`Map<string, V>` / `Set<string>` / `<State>`）**：在哈希表内部键槽位使用等宽 16B `UmbraStr` 前缀内联消灭短键指针间接寻址与跨纪元晋升拷贝。

---

## 2. 机制一：`std:json` 编译期单遍零拷贝强类型直解与直编（`JU-1`）

### 2.1 表面 API 与目标类型推导（零 `<T>` 泛型调用语法）

完全遵循 zray `M4-轻` 无泛型调用参数契约（与 `Array.withCapacity`、`Map.empty` 一致），依托双向类型推导（变量类型标注、函数 `Output` 返回类型、对象字段类型、函数实参期望类型及 `const [err, v]: [_, T] = try ...`）在编译期确定唯一具体目标类型 `T`：

```zx
import json from "std:json"

export type Event = {
    id: string,
    type: string,
    created_at: string
}

export type Input = string

export type Output = Event[]

export default function (in: Input): Output {
    return json.decode(in)
}
```

导出接口（位于 `std:json`，保留 `parse`/`tryParse`/`stringify`/`stringifyPretty`/Tape/OnDemand/Stream 100% 兼容）：

| 接口                      | 输入                        | 输出                               | 错误与语义                                                                                                                                                                                                                                                                                                       |
| :------------------------ | :-------------------------- | :--------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `json.decode(raw)`        | `string` 或 `u8[]`          | 目标类型 `T`（编译期必知具体类型） | 严格校验 RFC 8259、UTF-8、尾随空白外无多余 token、`MAX_DEPTH = 128`、拒绝同一对象内重复已知字段、校验必填字段完整性；失败抛 `InvalidJson` / `UnexpectedToken` / `UnexpectedEndOfInput` / `InvalidUnicodeEscape` / `IncorrectType` / `MissingField` / `DuplicateField` / `IntegerOverflow` / `DepthLimitExceeded` |
| `json.tryDecode(raw)`     | `string` 或 `u8[]`          | 目标可空类型 `T?`                  | JSON 语法/类型/缺字段失败时返回 `null`（内部 `OutOfMemory` 仍正常向上传播，绝不静默吞掉 OOM）                                                                                                                                                                                                                    |
| `json.encode(value)`      | 任意可编码静态类型 `T`      | `string`                           | 编译期按 `T` 静态布局直写紧凑 JSON（含 `-0.0 -> "0"` 归一化、控制字符转义、非有限浮点抛 `NonFiniteNumber`、`MAX_DEPTH = 128`）                                                                                                                                                                                   |
| `json.encodePretty(opts)` | `{ value: T, indent?: u8 }` | `string`                           | 编译期按 `T` 静态布局直写带缩进格式化 JSON（`indent` 默认 `2`，上限 `16`）                                                                                                                                                                                                                                       |

**支持的目标类型闭包**（前端分析器递归校验 `TypeTable`）：

- 标量：`bool`、`u8`、`u16`、`u32`、`u64`、`i32`、`i64`、`f32`、`f64`、`string`；
- 可空类型 `T?`：顶层或元素处遇到 JSON `null` 解为 `null`；作为对象可选字段 `name?: T` 时，**键未出现**或**键值为 `null`** 均解为 `null`（编码时 `name?: T` 为 `null` 输出 `"null"` 以保持无隐藏配置的往返确定性）；
- 连续序列：`T[]`（JSON Array `[...]`，支持空数组与几何扩容原地构建）与定长元组 `[A, B, ...]`（严格匹配固定元素个数的 JSON Array）；
- 对象与名义结构体 `{ f1: T1, f2?: T2, ... }`：默认**自动零分配跳过未声明的未知字段**，**拒绝同一对象中重复出现的已知字段**；
- 纯单元枚举 `enum Kind { Push, Watch }`：编码为变体名字符串 `"Push"`，解码按长度跳表 + 小端整字直匹变体名；
- 标签联合 `type Node = Leaf({ id: u64 }) | Empty`：无负载变体对应字符串 `"Empty"`，带负载变体对应单键外层标签对象 `{"Leaf":{"id":1}}`；
- 动态键值表 `Map<string, V>`：对应 JSON Object `{ "k": v, ... }`（重复键按 `Map` 契约保留最后一次，键直入 §4 `UmbraStr` 槽位）；
- 动态逃生口 `JsonValue`：允许强类型结构体中任意字段声明为 `payload: JsonValue`（仅对该子字段局部调用动态值物化，其余字段仍走零中间树单遍直解）。
- **编译期精准拦截**：若调用点无法推导出具体目标类型（如无类型标注的 `const x = json.decode(s)`），或目标类型含 `Set<T>`、`Vec<T, N>`、函数/闭包、能力、`ref`、`Task`、`Seq`/`Cursor`，前端直接报清晰诊断并指出具体字段路径。

### 2.2 四条架构死红线（严禁枚举与逐字段线性判断）

实现 `JU-1` 时必须严格遵守以下硬性禁令：

1. **严禁做成运行时枚举表或 `FieldMatcher` 循环查表**：不得在运行时构造字段名列表、`FieldMatcher` 桶数组或枚举迭代去逐个匹配字段。
2. **严禁生成 `if (eql(key, "a")) ... else if (eql(key, "b")) ...` 逐个字符串线性判断链**：无论是结构体字段名、纯单元枚举变体名还是标签联合变体名，一律不得生成逐项 `memcmp` / `std.mem.eql` 串行比较。
3. **严禁先跑全量 Stage-1 结构索引分配或先建 `JsonValue` DOM 再转换**：单遍游标直接在原始字节切片 `bytes` 上原地推进，除目标 `T[]` / `Map` 结果容器及真正含 `\` 转义的字符串外，中间过程 **0 堆/Arena 分配**。
4. **严禁源码模板拼接**：`compiler` 与 `genz` 严禁拼凑 `.zx` 或 `.zig` 字符串再解析，必须 100% 通过 `genz` 结构化 AST 构建器 + 统一 `printer` 输出。

### 2.3 对标 Blood `onepass.blood` 的四层单遍直解代码生成算法

```mermaid
flowchart TD
    A["进入对象 '{' (校验 depth < 128)"] --> B["第 1 层：零回退声明序快路径<br/>编译期预计算 '&quot;field&quot;:' 小端 u64/u32 常量<br/>双重叠 loadU64Le / loadU32Le 异或直匹"]
    B -->|"全部字段按声明序命中且遇 '}'"| F["单条位运算校验 (seen & req_mask) == req_mask<br/>直接组装结构体返回 (零回退、零分配)"]
    B -->|"遇乱序键 / 未知额外键 / 可选字段跳过"| C["保留已解出的前缀字段与游标 at (零丢弃)<br/>无缝切入第 2 层 fallback_loop"]
    C --> D{"SIMD/SWAR stopAt 扫出键 [klo..khi]<br/>是否纯无转义 ASCII?"}
    D -->|"是 (>99.99%)"| E["单次总边界守卫 bytes.len - klo >= klen<br/>编译期 switch(klen) 长度跳表 + 桶内 u64/u32 整字直匹"]
    D -->|"否 (含 '\\' 转义冷路径)"| E2["解码转义键后按 switch(len) + 整字直匹归入同一 slot"]
    E --> G{"hit < field_count?"}
    E2 --> G
    G -->|"未知键 (hit == count)"| H["SIMD skipValueAt 严格校验并飞速跳过整棵子值 (0 分配)"]
    G -->|"已知键 slot"| I["seen 位图 O(1) 判重 → 按 JsonTypeGroup 同类型合并解码臂<br/>无转义 string 直接返回原输入 16B 零拷贝切片"]
    H --> C
    I --> C
    C -->|"遇闭合 '}'"| F
```

#### 第 1 层：零回退声明序小端整字异或前缀直匹（对标 `onepass.blood:599-667` + `json.blood:239-277`）

- 绝大多数机器生成的 JSON（API 响应、日志、GH Archive 固定头部字段）均按固定字段顺序排列且键名无转义。
- `genz` 在编译期把每个字段 `slot` 的完整带引号与冒号字面量 `lit = "\"" + field_name + "\":"`（例如 `"\"id\":"` 长 `5`、`"\"type\":"` 长 `7`、`"\"created_at\":"` 长 `13`）预编码为小端整数常量，发射内联字面量匹配器 `matchLit(bytes, base, lit)`：
    - `8 <= L <= 16`：单次长度守卫 `bytes.len - base >= L` 后，**两次重叠未对齐 64 位小端加载 + 异或或归约**：
      `((loadU64Le(bytes, base) ^ W0) | (loadU64Le(bytes, base + L - 8) ^ W1)) == 0`
      仅 2 条加载 + 3 条位指令 + 1 次条件跳转，同时验完起始 `"`、全部键名字符、闭合 `"` 与冒号 `:`；
    - `4 <= L <= 7`：两次重叠 32 位小端加载 `((loadU32Le(bytes, base) ^ W0) | (loadU32Le(bytes, base + L - 4) ^ W1)) == 0`；
    - `L > 16`：按 8 字节步进 `loadU64Le(bytes, base + 8*k) == Wk` 加尾部重叠 `loadU64Le(bytes, base + L - 8) == W_tail`；
    - `L == 3`（空字段名 `"":`）：3 字节整数比较。
- 命中后直接令 `at = base + L`，内联跳过冒号后最常见的单空格 `if (at < bytes.len and bytes[at] == ' ') at += 1`，立即调用对应标量/字符串/子结构读取器写入拆箱栈变量 `j_f<slot>` 并置位 `seen |= (1 << slot)`。
- **零回退（Zero-Rewind）交接**：若中途任意位置未命中预期前缀（如 GH Archive 在 `"type"` 后紧跟未知大对象 `"actor":{...}`，或字段乱序、可选字段省略），**绝不回卷 `at` 重读已成功的字段**，`at` 保持在当前 `,` 或首键位置，带着已更新的 `j_f*` 与 `seen` 位图直接进入下方 `fallback_loop`。

#### 第 2 层：乱序回退循环——编译期 `switch (klen)` 长度跳表 + 小端整字直匹（对标 `json_raw_dispatch`）

- 键扫描快路径：以 `std:json` 8B SWAR `stringHits8` + 16B/32B SIMD `stopAt` 一步扫到首个 `"` / `\` / `< 0x20` 控制字节：
    - 若停在 `"`（无转义纯文本键 `kplain = true`）：得 `klo = ks + 1`、`klen = stop - klo`、`at = stop + 1`；
    - 外层做**单次总边界守卫** `if (klo <= bytes.len and bytes.len - klo >= klen)`，内部直接生成**按 `klen` 分桶的 Zig `switch (klen)` 跳表**！
    - 每个长度桶内所有同长度已知键均已由外层证明 `bytes[klo..klo + klen]` 绝对不越界，直接使用无边界检查的 `matchLitUnchecked`（`loadU64Le` / `loadU32Le` / `loadU16Le` / 单字节常量比较）映射至 `slot` 序号，落空返回哨兵 `field_count`（未知键）。
- 转义键慢路径（`!kplain`，仅当键本身含 `\` 转义时触发）：解码键名到小栈槽/临时切片后，同样走长度 `switch` + 整字比较归入同一 `slot` 编号。
- 冒号后分派：
    - `hit == field_count`（未知字段）：直接调用 `std:json` 单遍 SIMD `skipValueAt(bytes, &at, depth + 1)`——在飞速跳过字符串/数值/嵌套数组与对象的同时严格验证引号闭合、括号配平、UTF-8 合法性与深度上限 `128`，**0 内存分配**；
    - `hit < field_count`（已知字段）：检查 `(seen & (@as(u64, 1) << hit)) != 0`，重复出现立即抛 `error.DuplicateField`；否则置位 `seen` 并进入第 3 层合并解码臂。
- **枚举与标签联合变体名分派同理**：纯单元枚举与标签联合的外层变体键同样使用 `switch (len)` + 小端整字直匹定位变体序号，严禁生成线性字符串 `if-else` 链。

#### 第 3 层：64 槽位拆箱栈局部、单 `u64` 必填位图与同类型解码臂合并（对标 `JsonTypeGroup`）

- 当结构体字段数 `<= 64` 时：
    - **全拆箱栈槽**：所有标量、`string`、`T?`、`T[]` 均直接声明为栈局部变量 `j_f0..j_fN`（初始赋予零值/`""`/`null`/`&. {}`，无需包一层额外 `Optional` 再解包）；所有 `bool` 字段进一步压缩进单个 `j_bools: u64` 位掩码寄存器！
    - **单指令必填校验**：编译期算出所有非可空必填字段掩码 `req_mask: u64`；对象读到闭合 `}` 时仅需一条 `(seen & req_mask) != req_mask` 判断（完全命中时仅 1 条位与 + 1 条比较指令；缺失时抛 `error.MissingField`）。（当字段数 `> 64` 时，自动切换为 `[words]u64` 定长栈位图数组，无字段数量上限。）
    - **同类型解码臂合并（`JsonTypeGroup`）**：将结构体内类型完全相同的字段归入同一类型组（例如 `Event` 的 `0, 1, 2` 号字段同为 `string`），在乱序 `switch (hit)` 中生成单一共享臂：
      `0, 1, 2 => { const v = try readStringZeroCopy(bytes, &at); switch (hit) { 0 => j_f0 = v, 1 => j_f1 = v, 2 => j_f2 = v, else => unreachable } }`
      使一个含 30 个 `string` / `u64` 字段的宽结构体在乱序回退路径只生成 2 个解码调用点与 2 条错误恢复路径，彻底杜绝生成代码体积膨胀与 I-Cache 抖动。

#### 第 4 层：零拷贝字符串切片与对称强类型 `json.encode`

- **单趟 ASCII 免二次校验 + 任意长度零拷贝切片**：
    - `readStringZeroCopy` 从开引号后用 SWAR 8B + SIMD 16B/32B 扫描首个 `"` / `\` / `< 0x20`：
        - 若全段均为 `< 0x80` 可打印 ASCII 且以 `"` 闭合：因 ASCII 天然是合法 UTF-8，**无需二次调 UTF-8 校验器**，直接返回 `bytes[from..stop]`（**0 堆分配、0 拷贝、单趟扫完**）；
        - 若含 `>= 0x80` 非 ASCII 字节但无 `\` 转义：对非 ASCII 尾段 `bytes[first_non_ascii..stop]` 执行一次 SIMD UTF-8 校验，通过后同样直接返回 `bytes[from..stop]` 零拷贝切片；
        - 仅当确含 `\` 转义字符时：利用“任意 JSON 转义序列解码后的 UTF-8 字节数严格小于源文本长度”的不变量，在当前结果 Arena 中按 `stop - from` 一次性申请切片并原地解码收缩，零扩容重试。
- **编译期共享解码/编码函数去重**：按目标名义/结构类型 ID 在生成模块内缓存生成好的 `__zx_json_dec_<TypeId>` / `__zx_json_enc_<TypeId>` 辅助函数，嵌套复用同一类型或多处调用 `json.decode` 时全局只生成一份机器码，且天然支持递归类型（如树节点 `children: Node[]`）。
- **对称强类型 `json.encode` / `json.encodePretty`**：编译期把固定键前缀 `"{\"id\":"`、`",\"type\":"` 预拼为紧凑静态字面量（短前缀直接小端整字 `storeU64Le`/`storeU32Le` 写入），优先写入栈上 `[256]u8` 快路径缓冲（总长 `<= 256 B` 单次拷入结果 Arena 返回；超出 `256 B` 自动切换至 Arena 几何/预估缓冲继续写出，龙盒 `Dragonbox` 浮点 + 2 位查表整数 + SIMD 字符串转义扫描全链路直写）。

---

## 3. 机制二：通用模板/拼接去中间化与不外逃 `[128]u8` 栈上小缓冲快路径（`JU-2` 轨 A）

### 3.1 现存瓶颈实证

核查 [packages/genz/src/analysis/templates/](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/templates/build.rx)（`build.rx`、`format.zx`、`decimal.zx`、`concat.zx`）：

1. 单插值模板 `` `${x}` `` 未裁剪首尾空字符串字面量 `""`，生成了三元素切片 `&[_][]const u8{ "", digits, "" }` 并调用 `std.mem.concat(allocator, u8, ...)`，每次触发分配器虚表分发与堆/Arena 分配（导致 `u64_to_str` 耗时为 Blood 的 `3.40x`）；
2. 整数插值调用通用 `std.fmt.bufPrintIntToSlice(&buf, v, 10, .lower, .{})`，未走内联 2 位查表（`digits2`）快路径；
3. 大量仅在当前函数内作为 `map.get(k)` 查找键、比较操作数、字节统计或参数借用的短拼接字符串，明明完全不逃逸出当前函数栈帧，却依然占用 Arena 空间。

### 3.2 第一性原理通用降级规则（非单点特判）

1. **分段规范化与单段零拷贝直通（覆盖模板字符串与连续 `string + string` 链）**：
    - 将嵌套的字符串 `+` 二元表达式树与模板分段统一展平为分段序列 `Piece[]`；
    - 编译期合并相邻静态字符串字面量，并剔除所有长度为 `0` 的空字面量 `""`（若全部为空则直接折叠为静态 `""`）；
    - 若规范化后仅剩 **1 个已经是 `string` 类型的分段**（如 `` `${s}` ``、`"" + s + ""`），直接发射该分段表达式本身（**0 分配、0 拷贝**）。
2. **200 字节 `digits2` 查表高速十进制整数格式化**：
    - 为 `u8`/`u16`/`u32`/`u64`/`i32`/`i64` 插值提供共享 `inline` 2 位十进制倒写 helper（每次 `v % 100` 查 `100 × 2B` 静态数字对表写 2 字节，`v < 10` 单字节收尾，有符号负数安全取无符号幅值加 `'-'`），写入局部 `[20]u8` 栈槽返回切片。
3. **逃逸感知的 `[128]u8` 栈上小缓冲快路径 + 单次求长 Arena 直写回退**：
    - 联动 `genz` 既有放置与逃逸分析（`functions/body/execute/placement_*`）：判定当前拼接表达式结果 `E` 是否**严格不逃逸出当前函数帧且不跨循环迭代存活**：
        - **允许走栈缓冲的典型非逃逸场景**：仅用于 `==`/`!=` 比较、`.bytes`/`.length`/下标读取/`std:string` 只读查找、`map.get(k)` / `map.has(k)` / `set.has(k)` 查找、传给只读借用入参且返回值不别名该入参的函数（含 `std:log` 等 I/O 输出）；
        - **严禁走栈缓冲（必须走 Arena）的场景**：作为当前函数 `return` 值（或嵌入返回结构体/元组/数组）、写入 `loop` 跨迭代状态字段 `s.*`、写入 `mut` 外部容器/参数、提交至 `<State>`、或作为 `Map.set`/`Set.add` 键且可能走 `> 12 B` 外部指针引用（注：若 `Map.set` 内部对栈来源 `> 12 B` 键做 Arena 持久化或逃逸分析将 `Map.set` 键标为逃逸，则两者双重保险，推荐逃逸分析直接将流入容器写槽的表达式标为逃逸，规则极简且 100% 杜绝栈悬垂！）。
    - **代码生成形态**：
        - **非逃逸拼接**：累加各分段字节总长 `total_len`；发射 `var stack_buf: [128]u8 = undefined; const dst = if (total_len <= 128) stack_buf[0..total_len] else try allocator.alloc(u8, total_len);` 随后顺序 `@memcpy` 各分段字节（当所有分段均为编译期已知上界且总上界 `<= 128`，如 `` `id_${u64_val}` `` 最大 `3 + 20 = 23 <= 128`，直接静态消去 `else allocator.alloc` 分支，甚至可让纯计算函数彻底裁掉未使用的 `Allocator` 参数！）；
        - **逃逸拼接**：同样单次累加 `total_len`，`total_len == 0` 直返 `""`，否则 `try result_allocator.alloc(u8, total_len)` 后顺序内联 `@memcpy` 各分段，彻底替代 `std.mem.concat` 的二次切片数组遍历。

---

## 4. 机制三：`Map<string, V>` / `Set<string>` 内部键槽位 16 字节前缀内联（Umbra / German String，`JU-2` 轨 B）

### 4.1 精确 16 字节物理布局（小端 64 位硬件对称设计）

对外 `string` 保持 16 字节 `[]const u8`（`{ ptr, len }`）零变化；仅在 [packages/genz/src/analysis/map_runtime/](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/map_runtime/index.zx) 内部，当 `Map<K, V>` 或 `Set<K>` 的键类型 `K` 为 `string` 时，将 `Entry.key` 存储为 **16 字节、8 字节对齐的 `UmbraStr`**（与原 `[]const u8` 完全等宽，`Entry` 结构体字节大小零增长！）：

```text
偏移 (Bytes) :  0        4        8                         16
              +--------+--------+-------------------------+
len <= 12     | len:u32| s[0..4]| s[4..12] (未用高位填 0)  |  ← 全量内联，零外部指针！
              +--------+--------+-------------------------+
len >  12     | len:u32| s[0..4]| ptr: [*]const u8 (64位) |  ← 4B 前缀内联 + 外部字节指针
              +--------+--------+-------------------------+
64位寄存器视角: [==== word0: u64 ====][====== word1: u64 ======]
```

在小端架构（ARM64 与 x86_64）上的三大硬件级优势：

1. **单条 64 位寄存器指令淘汰 >99% 哈希冲突（零指针追逐）**：
    - 查找输入 `probe: []const u8` 在寄存器中构造 `probe_umbra = UmbraStr.fromSlice(probe)`（不分配内存）；
    - `eqlKey(entry_key, probe_umbra)` 第一步仅执行 **`if (entry_key.word0 != probe_umbra.word0) return false;`** —— 单条 64 位 `cmp` 指令同时完成 **`32 位长度 + 前 4 字节前缀`** 比对！哈希桶低 7 位 `h2` 偶发碰撞时，99.9% 在此直接短路返回 `false`，完全不解引用外部指针、不触发 L3/DRAM Cache Miss。
2. **`<= 12 B` 短键全内联：2 条整数指令判等 + 连续物理切片 + 跨纪元零拷贝晋升**：
    - 当 `len <= 12` 时，`word0` 相等后只需第二条 64 位比较 **`return entry_key.word1 == probe_umbra.word1;`** 即完成全部 12 字节精确判等，零 `memcmp` 调用；
    - 物理内存上 `s[0..4]`（偏移 `4..8`）与 `s[4..12]`（偏移 `8..16`）**天然连续组成 12 字节 `[4..16]`**！需要从稳定 `Entry` 借用 `[]const u8` 切片视图时，`(@as([*]const u8, @ptrCast(entry_key)) + 4)[0..entry_key.len]` 原地零搬移直出切片；
    - **`<State>` 跨纪元晋升（`promoteEpoch`）大幅加速**：当 `Map<string, V>` / `Set<string>` 驻留于共享 `<State>` 提交晋升时，`len <= 12` 的键字节就在 `Entry` 本体中，**直接跳过字符串 Arena 分配与拷贝（0 次额外分配）**，仅 `len > 12` 的键才将外部字节晋升至目标纪元 Arena 并刷新 `word1` 指针！
3. **`> 12 B` 长键前 4 字节免重比**：
    - 当 `word0` 相等且 `len > 12` 时，前 4 字节已证相等，若 `entry_key.ptr == probe.ptr` 直接返回 `true`，否则仅比对后缀 `std.mem.eql(u8, entry_key.ptr[4..len], probe.ptr[4..len])`（对于 `> 4 GiB` 的极端超大切片做编译/运行期 `u32` 上界守卫）。
4. **生命周期与 `keys`/迭代安全边界**：
    - 外部调用 `m.get(k)` / `m.has(k)` / `m.set(k, v)` / `m.delete(k)` 签名全部维持普通 `[]const u8` 不变，在 `map_runtime` 入口内联转换为 `UmbraStr`；
    - 若从 `Map`/`Set` 导出键列表或脱离 `Entry` 返回键切片：`len > 12` 直接复用 `ptr[0..len]` 切片，`len <= 12` 若目标切片需在 `Map` 扩容/销毁后独立存活则拷入当前结果 Arena（12B 定长小拷贝），在 `ZXC_RT_SCRUB=1` 下严格保证零悬垂指针。

---

## 5. 分阶段执行计划与严格互斥 `--owns` 子代理并发轨道（`JU-1..4`）

> **并发编排纪律（遵循 `AGENTS.md` §4）**：`CODEX_DELEGATION=off` 下，凡包含 ≥ 2 条独立轨道的阶段，主控必须先在 `docs/自举执行计划/plans/plan-NNN.md` 建档，再通过 `invoke_subagent`（显式指定 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`，并在 `Prompt` 中要求先通读根目录 `SKILL.md`；**严禁任何子代理运行 `zig build` 或无路径全局 `zxc format --write`**）按下方严格互斥的 `--owns` 边界并发派发 2–3 个子代理，完成后立即 `manage_subagents(Action="kill")` 清理，由主控经 `scripts/run_bounded.py` 统一串行构建与测试。

### 阶段一：`JU-1` — `std:json` 编译期单遍零拷贝强类型 `decode` / `tryDecode` / `encode` / `encodePretty`（3 轨并发）

- **轨 A（前端调用识别、双向目标类型推导与类型闭包校验）**
    - `--owns`：`packages/compiler/src/zx/analysis/analyzer/expressions/{calls,hints}/`、`packages/core/src/expression_table/`、`packages/compiler/src/zx/ir/`
    - 任务：识别 `std:json` 的 `decode` / `tryDecode` / `encode` / `encodePretty` 调用；打通 `const x: T = json.decode(s)`、函数返回位置、字段/实参期望位置及 `const [err, x]: [_, T] = try json.decode(s)` 的目标类型 `TypeId` 绑定；递归校验目标类型合法性（对缺失目标类型标注或不可序列化类型输出带字段路径的精确诊断）；在结构化 IR 中记录静态目标 `TypeId`（严禁源码模板合成）。
- **轨 B（`std:json` 单遍底层无分配扫描、严格跳过与转义/输出原语）**
    - `--owns`：`packages/std/src/json/`
    - 任务：在 `packages/std/src/json/` 导出 `decode`/`tryDecode`/`encode`/`encodePretty` 接口声明并提炼供 `genz` 生成代码直接调用的纯 ZX 高速叶原语——单趟 ASCII+引号/反斜杠 SWAR/SIMD `stopAt`、带深度上限 `128` 与 RFC 8259 完整语法/UTF-8 校验的单遍 SIMD `skipValueAt`、无转义零拷贝切片与带转义 `raw.len` 单次缓冲解码、以及 `encode` 标量/转义字符串缓冲追加器（保持既有 `parse`/`stringify`/Tape/OnDemand/Stream 100% 兼容）。
- **轨 C（`genz` 结构化单遍解码/编码 AST 生成器——对标 Blood `onepass.blood`）**
    - `--owns`：`packages/genz/src/analysis/json_codec/`（新建分形子目录）及 `packages/genz/src/analysis/expressions/` 对应分发点
    - 任务：100% 用 `genz` 结构化 AST 发射按 `TypeId` 去重缓存的单遍解码/编码函数——实现 ① 零回退声明序 `loadU64Le`/`loadU32Le` 异或前缀直匹快路径、② 乱序 `switch (klen)` 长度跳表分桶 + 桶内小端整字直匹（**零 `FieldMatcher` 枚举表、零线性 `if key == ...` 链**，同时覆盖枚举与标签联合变体名分派）、③ `<= 64` 槽位拆箱局部存储 + `seen`/`req_mask`/`j_bools` 单 `u64` 位图（`> 64` 字段位图数组扩展）+ 同类型字段合并解码臂 `JsonTypeGroup`、④ `[256]u8` 栈快路径 + 预拼键前缀整字写出的强类型 `encode`/`encodePretty`。
- **主控串行集成与试点验证**：先用最小 `Event { id: string, type: string, created_at: string }` 与嵌套/乱序/未知字段小样例做端到端生成 `.zig` 检查（确认生成代码中出现 `loadU64Le`/`loadU32Le` 前缀异或与 `switch (klen)` 跳表、零 `FieldMatcher`、零线性字符串 `eql` 链）并跑通单测。

### 阶段二：`JU-2` — 通用模板/拼接不外逃 `[128]u8` 栈缓冲快路径 + `Map`/`Set` 16B `UmbraStr` 键槽位（2 轨并发，收口修订版 `BT-14`）

- **轨 A（模板与字符串 `+` 拼接去中间化、`digits2` 查表整型格式化与 `[128]u8` 栈缓冲）**
    - `--owns`：`packages/genz/src/analysis/{templates,operators,functions/body/execute,arena_runtime}/`
    - 任务：展平并裁剪模板与字符串 `+` 拼接中的空字面量 `""`、合并相邻字面量、单 `string` 分段零拷贝直通；落地 200B `digits2` 查表十进制整数格式化；联动逃逸分析（确保流入 `return`/`loop` 状态/`mut` 外部槽位/`<State>`/`Map.set`/`Set.add` 的值标为逃逸），对严格不外逃且 `total_len <= 128` 的拼接直走 `[128]u8` 栈缓冲（静态上界 `<= 128` 时消去堆回退分支与死 `Allocator`），逃逸或超长拼接走单次 `total_len` 求和 + Arena 单次 `alloc` 直写。
- **轨 B（`map_runtime` 字符串键 16B `UmbraStr` 前缀内联与 `<State>` 跨纪元零拷贝晋升）**
    - `--owns`：`packages/genz/src/analysis/map_runtime/`
    - 任务：为顶层 `string` 键的 `Map<string, V>` 与 `Set<string>` 生成 16B `UmbraStr`（`len: u32` + `prefix: [4]u8` + `tail_or_ptr: u64`）键槽位、`fromSlice`、`word0`/`word1` 双 64 位寄存器比较 `eqlKey`、偏移 `[4..16]` 连续切片还原与独立存活拷贝保护，并升级 `promoteEpoch` 使 `<= 12 B` 内联键在 `<State>` 纪元晋升时零 Arena 字符串分配。
- **主控串行验证**：跑通 `test-state`、`test-map`、模板/所有权单测与 `ZXC_RT_SCRUB=1` 内存擦除校验。

### 阶段三：`JU-3` — 三阶段自编译不动点、新 `stage0` 晋升与零分配/GH Archive/BVR 隔离基准验收（前置：`JU-1` + `JU-2` `[x]`）

1. **主控三阶段不动点晋升**：清缓存执行单分区 `ReleaseSmall` `stage0 -> stage1 -> stage2 -> stage3`，验证 `stage2 == stage3` 逐字节一致、3× 空闲隔离 `smoke_stage1.py` 耗时与峰值 RSS 无退化，晋升新 `stage0` 并重编 `ReleaseFast` `zxc`。
2. **3 轨并发补齐回归矩阵与空闲隔离基准**：
    - **轨 A**（`--owns`：`packages/test/tests/standard/json/`）：新增 `typed_decode_test.zig` 全面覆盖声明序快路径、乱序字段、穿插超大未知嵌套字段跳过、重复已知字段报错、缺失必填字段报错、可空字段 `null` 与省略、转义键与转义值、枚举/标签联合/`Map<string, V>`/`JsonValue` 混用、`MAX_DEPTH = 128`、`checkAllAllocationFailures` 全失败点零泄漏，以及 **`CountingAllocator` 断言解码 `Event[]`（含 `> 23 B` 长事件名与 URL）时字符串本身 `0` 次堆分配、指针直指原 JSON 输入**；
    - **轨 B**（`--owns`：`packages/test/tests/` 非 `standard/json` 子目录）：新增局部模板栈缓冲逃逸边界测试（含循环内借用 vs 跨迭代状态保持 vs `Map.set` 长短键）与 `UmbraStr` `0B`/`1..4B`/`5..12B`/`13B+` 边界、哈希冲突前缀短路、`<State>` 10^5 次晋升及 `ZXC_RT_SCRUB=1`/`GUARD=1` 零悬垂测试；
    - **轨 C**（`--owns`：`skills/blood-as-teacher/`、`skills/simd-json-benchmark/`）：新增 GH Archive 事件流 `Event[]` 强类型 `json.decode` 对照基准，并将 `json_ndjson_64k` 增设 `json.decode` 强类型单行直解对照；主控在**完全空闲隔离环境**下实测验证：
        - `BT-14` 绑定基准组（`u64_to_str`、`str_push`、`str_join`、`vec_sort_str`、`map_str_insert`、`nested_map_vec_mut`）全组 `<= 1.06x` Blood 且 RSS `<= 1.50x` Blood（达标后同步勾选 `[x] BT-14`）；
        - GH Archive `Event[]` 强类型 `json.decode` 字符串分配次数 `== 0`，总分配次数仅为结果数组扩容块（热 Arena 复用下 `0` 次系统堆分配），吞吐对标/超越同机 Blood `std.json.decode`。

### 阶段四：`JU-4` — `zxc lint` 写法引导、工具链自举热点采用与四语种文档防漂移闭环（前置：`JU-3` `[x]`，3 轨并发）

- **轨 A（`zxc lint` 单一事实源引导规则）**
    - `--owns`：`packages/lint/src/`
    - 任务：新增语义级提示规则 `prefer-typed-json-decode`（当检测到调用 `json.parse` / `json.tryParse` 后返回值不逃逸且仅做静态固定键名拆解时，提示改用零中间 DOM 的 `json.decode` / `json.tryDecode`），补齐正反例单测并清洗全仓零误报。
- **轨 B（工具链静态 Schema JSON 读取点升级）**
    - `--owns`：`packages/{pkgs,cli}/src/` 中静态结构 JSON 解析模块
    - 任务：在已晋升的新 `stage0` 支持下，将 `pkgs`/`cli` 中手写 `json.parse` + 逐字段 `match JsonValue` 的静态配置/锁文件/协议报文解析升级为简洁的强类型 `json.decode` / `json.encode`，净删样板拆解代码并降低内存占用。
- **轨 C（全仓规范、技能与官网四语种文档同步 + 防漂移测试）**
    - `--owns`：`SKILL.md`、`rules/`、`docs/{zx_design_doc,blood_as_teacher}.md`、`packages/website/content/docs/{en,zh,ja,ko}/`、`packages/test/tests/docs/`
    - 任务：在语言手册与官网四语种 `std:json` 文档中补充 `json.decode` / `json.tryDecode` / `json.encode` / `json.encodePretty` 标准用法（内部实现规范不写入官网用户文档），并将示例代码纳入 `doc_examples_drift_test.ts` 真实编译器校验全绿。
