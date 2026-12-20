# zray 标准库

独立包包含标准接口声明、模块清单和静态原生实现。通过 `std:` 导入使用；
Zig 宿主可消费 `zxc_std` 模块，并按产物传入 `abi` 构建参数，不共享覆盖不同 ABI。

数值转换与解析可通过 `std:integer` 和 `std:float` 使用。这些函数无分配、无外部状态，支持并发调用。

## 操作系统路径与参数

`std:fs.writeFileAtomic({ path, data, make_path })` 在目标目录写完临时文件后原子替换目标。`path` 和 `data` 使用 `u8[]`，`make_path` 控制是否创建缺失的父目录。文本路径可用 `std:bytes.fromText` 转为字节视图。

`std:fs.readdirMetadata(path)` 校验返回的文件名。遇到非法 UTF-8 文件名时返回 `InvalidPath`。

`std:child_process.spawnSyncBytes({ argv, max_stdout_bytes, max_stderr_bytes })` 使用调用方的参数数组，首项为可执行文件，其余项为参数。每项都是 `u8[]`，可传递操作系统支持的路径字节。参数中的 NUL 会报错。该接口继承当前目录和环境，返回的 stdout、stderr 以及退出状态与 `spawnSync` 相同。

## 文本切片与域名

`std:encoding.sliceBytes(text, start, end)` 按字节偏移切片。两个偏移都必须位于 UTF-8 字符边界，切入多字节字符时返回 `InvalidRange`。

## 整数宽度转换

无损整数拓宽（如 `u8`/`u16`/`u32` → `u64`、`u32`/`i32` → `i64`）在 ZX 中自动生效；涉及变窄或有损转换时通过 `std:integer` 显式检查：

```zx
import integer from "std:integer"
```

| 函数     | 输入 → 输出   | 语义                                     |
| -------- | ------------- | ---------------------------------------- |
| `narrow` | `u64` → `u32` | 大于 4294967295 时返回 `IntegerOverflow` |

`narrow` 是检查范围的转换，不会截断或环绕。调用者需要处理或传播 `IntegerOverflow`。

`hash(u64)` 与 `hash32(u32)` 返回 seed 为 0 的 Wyhash 64 位值，分别读取输入整数本机字节序的 8 字节和 4 字节。它们无分配、支持并发；索引需要与四字节键的哈希保持一致时使用 `hash32`。

## 浮点转换与解析

```zx
import float from "std:float"
```

| 函数       | 输入 → 输出     | 语义                                                     |
| ---------- | --------------- | -------------------------------------------------------- |
| `narrow`   | `f64` → `f32`   | 按目标浮点精度舍入，遵循 Zig `@floatCast` 的数值转换语义 |
| `widen`    | `f32` → `f64`   | 有限值精确拓宽，保留正负零                               |
| `bits`     | `f64` → `u64`   | 返回当前浮点值的位表示，区分正负零                       |
| `isFinite` | `f64` → `bool`  | NaN 和正负无穷返回 `false`                               |
| `parse32`  | `u8[]` → `f32?` | 直接按 f32 解析，非法文本返回 `null`                     |
| `parse64`  | `u8[]` → `f64?` | 直接按 f64 解析，非法文本返回 `null`                     |

解析接受当前 Zig `std.fmt.parseFloat` 支持的完整浮点文本。它不采用只读取文本前缀的 JavaScript `parseFloat` 规则，也不自动排除非有限结果；需要有限数值的应用应继续调用 `isFinite` 检查。`parse32` 不经过 f64 中间结果，避免额外一次舍入。

`narrow` 和 `widen` 执行数值转换；`bits` 读取当前 f64 的位表示。NaN payload 的可移植性由目标平台决定。

## 字符串列表连接

`std:string.join(separator, values)` 按原顺序连接字符串列表，仅在相邻元素之间插入分隔符。空列表返回空字符串；空元素保留，不做路径归一化、转义或编码转换。

```zx
import strings from "std:string"

export type Input = string[]

export type Output = string

export default function (in: Input): Output {
    return strings.join(", ", in)
}
```

连接使用线性文本构造并分配结果字符串，分配失败传播 `OutOfMemory`。函数没有外部状态，支持并发调用。

## 字节切片扫描与比较

```zx
import bytes from "std:bytes"
```

| 函数                | 输入 → 输出                     | 语义                                                                                           |
| ------------------- | ------------------------------- | ---------------------------------------------------------------------------------------------- |
| `count`             | `(u8[], u8)` → `u64`            | 统计借用字节切片中等于目标字节的元素个数                                                       |
| `indexOfScalar`     | `(u8[], u64, u8)` → `u64?`      | 从指定偏移起查找目标字节的首次位置                                                             |
| `lastIndexOfScalar` | `(u8[], u8)` → `u64?`           | 查找目标字节在切片中的最后一次位置                                                             |
| `indexOfSlice`      | `(u8[], u64, u8[])` → `u64?`    | 从指定偏移起查找子切片的首次位置                                                               |
| `indexOfText`       | `(u8[], u64, string)` → `u64?`  | 从指定偏移起查找文本子串的首次位置                                                             |
| `lastIndexOfSlice`  | `(u8[], u8[])` → `u64?`         | 查找子切片在切片中的最后一次位置                                                               |
| `lastIndexOfText`   | `(u8[], string)` → `u64?`       | 查找文本子串在切片中的最后一次位置                                                             |
| `startsWith`        | `(u8[], u64, u8[])` → `bool`    | 判断从指定偏移起的后缀是否以给定前缀开头                                                       |
| `startsWithText`    | `(u8[], u64, string)` → `bool`  | 判断从指定偏移起的后缀是否以给定文本前缀开头                                                   |
| `allEqual`          | `(u8[], u64, u64, u8)` → `bool` | 判断半开区间 [start, end) 内的字节是否全部等于给定值。空区间返回 true，越界报 IndexOutOfBounds |
| `equals`            | `(u8[], u8[])` → `bool`         | 按字节比较两个切片是否完全相等                                                                 |
| `lessThan`          | `(u8[], u8[])` → `bool`         | 按无符号字节字典序比较左侧切片是否小于右侧切片                                                 |

`std:bytes` 直接扫描或比较借用切片，不分配内存、不做字符编码校验，支持并发调用。
`hash(bytes)` 返回 seed 为 0 的 Wyhash 64 位值，可用于内存哈希索引。
`hashSeeded(seed, bytes)` 使用指定的起始值，可将多个独立字段按顺序组成同一个索引键。

## 命令行参数解析（std:cli）

```zx
import {
    commandsInfo,
    formatError,
    formatHelp,
    formatUsage,
    OptionKind,
    OptionRule,
    parse,
    ParseResult
} from "std:cli"
```

`std:cli` 完全由纯 ZX 实现（零手写 Zig、零 `.d.zx` 外部声明），用于构建声明式 CLI 命令树、通用解析参数、校验跨选项约束并自动生成帮助与用法文本：

- **扁平命令树**：`CliSpec` 通过 `commands: CommandSpec[]` 与索引引用组织多级子命令，支持别名、独立根执行回退（`root_executable`）以及隐藏选项。
- **选项类型与提取**：支持 `OptionKind` 中的 `Flag`（含 `negatable` `--no-*`）、`String`、`Int`、`Float`、`StringList`、`Enum` 与 `Positional`，搭配 `getBool`/`getString`/`getInt`/`getFloat`/`getStringList` 读取绑定结果与默认值。
- **跨选项约束**：通过 `OptionRule` 声明 `Required`、`Requires`、`Conflicts` 与 `OneOf`，并在解析前自动检验 Schema 一致性。
- **帮助与元数据**：`ParseResult` 统一返回 `Matched`、`Help(command_id)`、`Version` 或结构化 `Error(ParseError)`；`formatHelp` / `formatUsage` / `formatError` 自动渲染标准排版，`commandsInfo(spec)` 导出全量可见命令路径与摘要，供工具链自动生成文档与一致性校验复用。

## 源码型标准库复用契约（FS-1）

`packages/std/modules.json` 支持通过 `"kind": "source"` 注册纯 ZX/RX 标准库模块（例如 `"std:cli"`）：

```json
{
    "specifier": "std:cli",
    "kind": "source",
    "root": "src/cli",
    "entry": "src/cli/index.zx"
}
```

- **按需编译嵌入**：构建阶段通过 `standard_source_catalog` 收集声明目录中的源码，分析阶段以独立依赖作用域注入 `std:<name>` 包入口；未被项目导入时保持零体积、零运行时与零 FFI 边界开销，下游启用 `--report-unreferenced` 时也不会误报内建源码目录。
- **纯值模块对齐**：后续 `FS-1` 将 `json`、`url`、`path`、`querystring`、`encoding`、`math`、`bytes` 与纯算法 `string` 等模块迁入纯 RX/ZX 时，直接沿用该 `"kind": "source"` 清单条目与目录组织契约，无需额外 Zig 桥接或专用加载路径。
