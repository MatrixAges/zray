# cli

## Intent：最终目标

提供唯一的 zxc 可执行文件，集中处理命令与系统交互。

## Data：实现范围

命令分发、项目装载、包管理命令、缓存落盘、watch、外部工具调用及发行资源装配。既有运行回归在 tests/runtime，示例在 examples。

## Edges：职责边界

编译语义通过 compiler 包完成。标准库源码属于 std；CLI 将其作为发行资源嵌入，不另存一份实现。compiler 不依赖 CLI。

## Answer：构建与验证

```sh
zig build
zig build test
```

仓库根目录使用 `zig build dist` 生成可分发程序与许可证。离线归档选项为 `-Dzig-archive=/absolute/path/to/archive`。成功标准包括既有运行回归，以及在空 PATH 下使用内嵌工具链完成真实构建。

## 命令总览

CLI 全部命令与子命令统一注册在 `"std:cli"` 命令树中；支持在任意层级附加 `-h` / `--help` 查看结构化帮助，并通过 `zxc --commands-json`（基于 `std:cli` `commandsInfo`）输出当前全量命令清单：

| 命令                      | 说明                                                                                                  |
| ------------------------- | ----------------------------------------------------------------------------------------------------- |
| `zxc <source>`            | 编译单个 ZX 或 RX 模块并生成 Zig 源码                                                                 |
| `zxc build`               | 构建本机可执行程序、Node 原生插件或发布库产物                                                         |
| `zxc format`              | 格式化 ZX、RX 或包配置与锁文件（`--check` / `--write`）                                               |
| `zxc lint`                | 对源码、清单、整包语义图或工作区执行静态检查                                                          |
| `zxc check`               | 检查 ZX/RX 源码的所有权、循环复制与未引用项                                                           |
| `zxc verify`              | 对 ZX 模块或清单公开模块执行 SMT 形式化验证                                                           |
| `zxc fpga`                | 从 ZX 硬件模块生成 SystemVerilog 内核                                                                 |
| `zxc pkg init`            | 创建新的 `pkg.yaml` 清单                                                                              |
| `zxc pkg install`         | 安装包依赖并更新 `pkg.lock.json`                                                                      |
| `zxc pkg inspect`         | 以 JSON 输出清单摘要                                                                                  |
| `zxc pkg workspace`       | 检查工作区成员与共享配置                                                                              |
| `zxc pkg graph`           | 打印解析后的依赖拓扑图                                                                                |
| `zxc pkg index`           | 查看索引中可用的包元数据                                                                              |
| `zxc pkg resolve`         | 按版本范围解析索引中的目标包版本                                                                      |
| `zxc check-rx`            | 独立检查一组 RX 模块或 RX 入口项目                                                                    |
| `zxc map`                 | 列出模块路径、导出签名（`--sig`）、依赖和副作用（`--deps`），支持 `--json`                            |
| `zxc show`                | 查看模块信息，用 `--callers` 查找调用位置，支持 `--json`                                              |
| `zxc profile`             | 用 `--static` 统计生成的 Zig 代码中的复制、内存分配和边界检查，用 `--compare` 对比基线，支持 `--json` |
| `zxc test`                | 按变更分类、缓存并运行受影响的测试（`--changed`、`--since`、`--classify-only`、`--json`）             |
| `zxc report-unreferenced` | 合并跨包未引用分析 JSON 报告                                                                          |

可通过 `zxc pkg --help`、`zxc <command> --help` 或 `zxc pkg <subcommand> --help` 查看每一级完整参数与互斥规则说明。

## RX 应用构建

普通 RX 模块中的 Call.fn、Call.module、Return、Task 与 Switch 可以直接构建应用：

```sh
zxc build workflow.rx --out build/workflow

./build/workflow '{"value": 41}'
```

输入 JSON 必须符合从 Call.in 与函数 Input 推导出的模块类型；void Input 默认不接收业务参数；若入口依赖显式 process 能力，可接收原始 argv。非 void Input 使用单个 JSON 参数。默认将返回值写为 JSON，void 输出写为 null；返回值（含嵌套字段）中的 NaN 或正负 Infinity 会在写出前返回 NonFiniteJsonNumber，不转换为字符串或 null。--result discard 关闭返回值输出，也不执行 JSON 有限数检查。

| 用法                                          | 行为                                                       |
| --------------------------------------------- | ---------------------------------------------------------- |
| `zxc workflow.rx --out workflow.zig`          | 输出 Zig 源码；原生模块所需类型另写入 workflow.zig.abi.zig |
| `zxc build workflow.rx --out build/workflow`  | 使用内嵌工具链构建可执行应用                               |
| `--project pkg.yaml`                          | 使用既有包解析及原生模块配置                               |
| `--cache-stats` / `--no-cache`                | 报告或关闭 Zig 代码生成缓存；RX 语义推导当前重新执行       |
| `--watch`                                     | 观察 RX、ZX 依赖、配置及后端依赖，变化后重新构建并安全发布 |
| `--watch --run -- [应用参数]`                 | 成功构建后运行或重启本机原生应用；失败时旧实例继续运行     |
| `--asm` / `--target` / `--cpu` / `--optimize` | 沿用既有应用构建选项                                       |
| `--solver`                                    | 使用指定证明求解器；包含形式化契约时构建仍必须通过证明     |

service 相对当前模块文件解析；同一个服务文件在所有调用处共享一个输入输出契约。入口递归装载 Import 和 service，先检查完整依赖图无环，再共同推导类型并生成代码。Import 不触发执行。

RX 与直接函数路径受项目根边界约束。已声明依赖包沿既有 package scope 解析；无包配置时导入闭包也检查物理路径。默认构建不启动业务程序；显式 `--watch --run` 提供开发期进程重启，参数、Store 重置和进程清理边界见 [开发热重载 reference](../../docs/2026-10-05/开发热重载参考.md)。

RX 支持独立 verify 与 fpga 命令，使用与 ZX 相同的证明和硬件后端；详见 [RX 证明与硬件 reference](../../docs/2026-10-05/RX证明与硬件参考.md)。RX 支持 `zxc format file.rx --check/--write`，规则与边界见 [RX 格式化参考](../../docs/2026-10-05/RX格式化参考.md)。源码包现在支持统一 lib 发布，可在同一公开集合中包含 RX 与 ZX 模块；直接文件构建归一为默认公开模块，见 [统一库设计](../../docs/2026-10-05/统一库设计.md)。Store 声明、Call.in 读取视图与单 Object setter 支持源码生成及原生 app；应用启动时初始化共享内存，进程结束后释放，不自动落盘。纯计算 Parallel Call/Task 与 HTTP Gateway 已接通；事件订阅和调度尚未实现。语法和公开库接口见 [RX reference](../compiler/src/rx/README.md)。

`zxc verify path/to/pkg.yaml --solver /path/to/z3 --out build/proof` 加载源码清单的全部 `exports`，统一联结后逐个验证公开可调用模块；纯类型模块仅报告接口校验通过。清单必须声明 exports。`--out` 在此作为文件名前缀，每个模块使用 `前缀.公开名称摘要.smt2` 及配套证据文件，避免多个导出相互覆盖；省略时沿用默认证明缓存路径。任一公开入口存在反例、不支持的证明语义或求解失败，命令退出非零。该命令沿用现有证明范围，不证明任意业务意图，包级发布使用下面的 build 命令。

已编译库的清单使用 `library: library.zxcir` 指定包内产物，exports 使用模块选择：

```yaml
name: workflow
version: 1.0.0
library: library.zxcir
exports:
    ./choose:
        module: choose
    ./read:
        module: read
```

消费方在 dependencies 中声明 workflow，再使用 `import choose from "workflow/choose"`。`zxc build main.zx --out app` 自动按依赖作用域读取和校验产物，分析阶段同一实例只解码一次；含原生配置的包还会在配置阶段读取产物绑定身份；库不需要携带原 RX/ZX 实现源码。类型导入仍限于产物明确公开的类型。无效、不兼容或缺少指定公开模块的产物直接报错，不回退到源码。

源码包仍使用 exports 的字符串实现路径；两种目标不能混用，library 必须搭配 exports 且不能使用 entry。当前已编译输入跳过语义产物缓存，`--cache-stats` 会说明这一点；解析及代码生成缓存仍可使用。源码 exports 包已支持多模块发布、原生资源重绑定，以及导入编译包后再次发布。已编译清单也可作为公开模块验证与库重新发布输入，沿用产物版本、接口及后端能力检查。编译库保留 Store 初值、身份和授权，消费应用生成共享状态；生命周期边界见统一库发布与 Store 参考。

## 包的公开模块

应用、可执行程序和服务在 `pkg.yaml` 中用 `entry` 指定入口，只接受包内的 `.rx` 文件（含 `.gateway.rx`）。例如 `zxc pkg init arithmetic --entry main.rx`。

源码库用 `exports` 列出公开模块，与 `entry` 互斥。编排模块直接指向 `.rx`，纯计算、类型或常量模块直接指向 `.zx`，无需空的 `.rx` 包装文件。

```yaml
name: arithmetic
version: 1.0.0
exports:
    ./increment: increment.zx
    ./multiply: multiply.zx
```

已声明该包依赖的消费者可导入 `arithmetic/increment` 与 `arithmetic/multiply`；包内部可以使用相同公开名称自引用。`.` 表示默认公开模块，没有声明时不自动提供。公开路径不能包含空段、上级目录或通配符；实现路径必须位于包内，消费时继续进行物理路径检查。

发布全部公开模块：

```sh
zxc build pkg.yaml --mode lib --out dist/arithmetic
```

输出包含 library.zxcir、pkg.yaml、build.zig、公共与内部 Zig 模块、共享 ABI 及原生资源。消费方不需要原 RX/ZX 实现源码。使用 Zig 的路径依赖时，通过 `dependency.module("./increment")` 获取公开模块；名称完整保留 exports 键，默认公开模块使用 `dependency.module(".")`。直接文件构建保留既有 Zig `library` 模块名与 `root.zig` 文件，zxc 则通过默认包导入消费；不再发布 source/module_0.zx。调用 execute 时沿用生成签名，例如 `try increment.execute(&arena, value)`。

构建先验证所有公开模块的契约，再从暂存目录发布；`--watch` 沿用输入变化检查，`--cache-stats` 可观察模块级 Zig 生成复用。原生路径与 ABI 别名随包搬迁，外部系统库和外部头文件搜索路径仍是显式构建要求。

详见 [统一库发布 reference](../../docs/2026-10-05/统一库发布参考.md)；完整设计与剩余边界见 [统一库设计](../../docs/2026-10-05/统一库设计.md)。

## WebAssembly

`zxc build main.zx --target wasm32-wasi --out main.wasm` 生成 WASI preview1 命令应用；`--target wasm32-freestanding` 生成可由标准 WebAssembly 宿主实例化的调用模块。ZX 与普通 RX 共用生成管线，RX Store 在实例内跨调用保留。freestanding 提供 JSON 输入输出及标量直接调用，显式管理请求与状态生命周期，不提供 OS I/O、进程或 Gateway。构建命令、导出 ABI、错误与内存边界见 [WASM reference](../../docs/2026-10-05/WASM参考.md)。

## Node 原生插件

`zxc build main.zx --host node --out addon.node` 生成 Node-API 6 插件及 `addon.cjs`、`addon.d.cts`。Node 使用 `require("./addon.cjs").execute(input)`，ESM/TypeScript 使用 `import { execute } from "./addon.cjs"`；声明自动导出 Input、Output、execute 和 executeAsync，支持 NodeNext 类型检查。`await executeAsync(input)` 通过 Node 工作池执行原生计算，同一 Store 的任务按提交顺序执行。插件直接转换 JavaScript 值，不通过 JSON 中转；64 位整数使用 BigInt，void 输出为 undefined，RX Store 按插件函数实例保留。Windows 构建通过 --node-lib 指定对应架构的 Node 导入库。类型、生命周期与当前能力边界见 [N-API reference](../../docs/2026-10-05/NAPI参考.md)。
