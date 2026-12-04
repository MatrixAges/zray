# Wave 123 自举执行记录（已验收 · 2026-11-29）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                                   |
| ------------- | ---------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 串行收口 Core、Genz、Compiler 和 CLI 三轮迁移，验证正式构建与引导链。                                                  |
| Data · 证据   | Git 基线 `100f3dda3`、Wave 122 Stage 2、Wave 80 固定基线、生成产物与串行套件。                                         |
| Edges · 边界  | Genz 的 `uniqueness/atomic` 与 `partition` 路径受保护。Zig 保留平台 I/O 和生成 ABI 的借用适配。                        |
| Answer · 验收 | Stage 1 限时探活，Stage 2 与 Stage 3 二进制和生成 Zig 一致，冷性能达标，根构建与十组套件通过。最终只登记本波 Stage 2。 |

## 集成

- 注销 29 个已经退出 Zig 调用链的生成入口。JSON 深度检查使用独立的 `artifact_json_depth`。`output_changes` 仍由输出清单更新调用，`attribute_content` 与 `call_rule` 仍由 `bootstrap-parser` 安装。
- `verification_requirements` 加入主清单，库封套直接读取 ZX 常量，库入口和 Store 初始化器的发布进入 RX 循环。
- Pkgs 工作区查询和 CLI 的 Windows 路径分支接入编译器的 ZX 路径解析。分区驱动直接读取生成的清单。Genz 的宿主元数据 ABI 适配收回既有文件。
- 名称、间接文本、借用列表与时间戳读取调用对齐 Core 借用契约。唯一性分析借用原有切片的长度列，原子句柄只用于单元格读取。快照比较使用保持符号顺序的高位字，二进制快照仍读写原始位表示。

```mermaid
flowchart LR
    Inputs[CLI 与 Pkgs 路径] --> Path[ZX 路径解析]
    Compiler[Compiler 构建清单] --> Rules[结构化 RX 与 ZX 生成]
    Rules --> Publish[库入口与初始化器 Store]
    Rules --> Core[Core 借用列]
    Core --> Genz[Genz AST 与结构化输出]
    Genz --> Files[分区 Zig 与文件清单]
    Files --> Driver[Zig 构建驱动]
```

## 治理审计

| 指标                     |   CLI | Compiler |    Genz |  Core |  Pkgs |     Std | Lint |    合计 |
| ------------------------ | ----: | -------: | ------: | ----: | ----: | ------: | ---: | ------: |
| 非 seed Zig 文件         | 59→49 |  216→148 |   97→91 | 41→35 |   2→2 |   87→87 |  2→2 | 504→414 |
| seed Zig 文件            |   0→0 |    84→84 | 133→133 |   0→0 |   0→0 |     0→0 |  0→0 | 217→217 |
| `.d.zx` 文件             | 24→24 |      7→6 |   23→22 | 13→10 |   0→0 |   23→23 |  0→0 |   90→85 |
| `.d.zx` 函数声明         | 17→15 |      2→0 |     7→6 | 59→44 |   0→0 | 190→190 |  0→0 | 275→255 |
| `opaque`                 |   0→0 |      0→0 |     0→0 |   3→1 |   0→0 |     0→0 |  0→0 |     3→1 |
| `mutable_opaque`         |   0→0 |      0→0 |     2→2 |   0→0 |   0→0 |     0→0 |  0→0 |     2→2 |
| `.store.rx`              | 29→29 |    74→81 |   31→32 |   0→0 |   1→1 |     0→0 |  0→0 | 135→143 |
| RX `<Loop>`              | 79→79 |  106→112 |   52→52 |   0→0 |   0→0 |     0→0 |  1→1 | 238→244 |
| 授权 setter 的 `void` ZX | 37→37 |    63→69 |   46→47 |   0→0 |   1→1 |     0→0 |  0→0 | 147→154 |
| 非 setter 的 `void` ZX   |   0→0 |      0→0 |     0→0 |   0→0 |   0→0 |     0→0 |  0→0 |     0→0 |
| `@ptrCast`               | 85→69 |  449→430 | 253→246 | 52→48 | 42→42 |     3→3 |  0→0 | 884→838 |
| `anyopaque`              |   2→2 |      2→2 |   11→10 | 65→53 |   0→0 |     1→1 |  0→0 |   81→68 |

统计各包的 `src` 与 `interfaces`。业务声明 85→65，非 CLI Store 106→114。新增 Zig 路径 0 个。唯一剩余的只读 `opaque` 为 `AtomicRows`，8 处原子单元格读取保持原有用途。另有 3 个测试夹具以 `Node = opaque` 覆盖原生引用语言契约。

四类越界新增均为 0。RX `host.*` 调用、`U32Buffer`、直接写内存、手动 Arena、`zig:*` 导入及 `packages/std` 可变句柄与原子接口均为 0。两处受保护的 Genz 路径通过差异检查。

## 三阶段自编译

Darwin arm64，Zig 0.17.1，`ReleaseSmall`，四个生成分区。Wave 122 Stage 2 的 SHA-256 为 `8c13ebedf97a4678ebdda4f8845671008c1a3070d120fb267e05338b22e01cc8`。

```mermaid
flowchart LR
    W122[Wave 122 Stage 2] --> S1[Wave 123 Stage 1]
    S1 --> Smoke[30 秒限时 main 探活]
    Smoke --> S2[Wave 123 Stage 2]
    S2 --> S3[Wave 123 Stage 3]
    S2 --> Check[二进制和生成文件比对]
    S3 --> Check
```

Stage 1 探活生成 10,424 个 Zig 文件。三阶段各通过 29/29 步，二进制 SHA-256 均为 `3e281b5d91eefb7a3d625a9b8035b83fad79ecacac13ef6a5c16f24584adbe66`。

Stage 2 和 Stage 3 使用各自的空输出和函数缓存，结果为 **`PARITY_EXACT 14556`**。其中 `main` 10,424、`execution` 3,630、`collections` 72、`constant_seed` 28、`growth` 172、`host` 200、`partition_seed` 14、`snapshot_seed` 15、标准 ABI 1。

## 冷 `main` 基准

两版 Stage 2 使用同一份 Wave 123 四分区清单。每次从空输出和函数缓存启动，三轮交错执行，单轮的 10,424 个生成 Zig 文件均逐字节一致。

| 轮次 | 引导器   | 墙钟秒 | 用户 CPU 秒 | 系统 CPU 秒 | CPU 合计秒 | 峰值 RSS（B） |
| ---: | -------- | -----: | ----------: | ----------: | ---------: | ------------: |
|    1 | Wave 122 |   4.72 |       14.38 |        2.81 |      17.19 | 1,649,852,416 |
|    1 | Wave 123 |   4.66 |       14.33 |        2.76 |      17.09 | 1,693,564,928 |
|    2 | Wave 123 |   4.59 |       14.37 |        2.58 |      16.95 | 1,694,416,896 |
|    2 | Wave 122 |   4.75 |       14.33 |        2.83 |      17.16 | 1,652,211,712 |
|    3 | Wave 122 |   4.67 |       14.36 |        2.70 |      17.06 | 1,654,276,096 |
|    3 | Wave 123 |   4.61 |       14.39 |        2.58 |      16.97 | 1,694,924,800 |

| 中位数            | 墙钟秒 | CPU 秒 | 峰值 RSS（B） | Wave 123 墙钟 / CPU 差值 | 容差          |
| ----------------- | -----: | -----: | ------------: | -----------------------: | ------------- |
| Wave 123          |   4.61 |  16.97 | 1,694,416,896 |                        — | —             |
| Wave 122 同源对照 |   4.72 |  17.16 | 1,652,211,712 |      -0.11 秒 / -0.19 秒 | ≤ +1 秒，通过 |
| Wave 122 历史记录 |   4.57 |  16.90 | 1,649,688,576 |      +0.04 秒 / +0.07 秒 | ≤ +1 秒，通过 |
| Wave 80 固定基线  |   3.01 |  14.59 |             — |      +1.60 秒 / +2.38 秒 | ≤ +3 秒，通过 |

峰值 RSS 较同源对照增加 42,205,184 B。`uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain` 和 `uniqueness_memo_write` 的包装调用及分区入口均使用 `callValue`。

## 静态检查与串行回归

本波 ReleaseSmall CLI 逐文件通过 `fmt --check` 与 `lint`，两项各 718/718 个 RX/ZX 文件。`zig ast-check` 通过 186/186 个 Zig 文件，`git diff --check` 通过。

|   顺序 | 范围                                           | 结果                                                           |
| -----: | ---------------------------------------------- | -------------------------------------------------------------- |
| 根构建 | 默认 `zig build`                               | 86/86 步                                                       |
|      1 | Core `ReleaseSafe`                             | 1/1 步                                                         |
|      2 | Genz `ReleaseSafe`                             | 5/5 步                                                         |
|      3 | Lint seed `ReleaseSafe`                        | 5/5 步                                                         |
|      4 | Compiler 空 `stage0`，`ReleaseSafe`            | 41/41 步                                                       |
|      5 | Compiler 测试，`ReleaseSafe`，Stage 2          | 33/33 步，372/372 项通过                                       |
|      6 | Pkgs `ReleaseSafe`，Stage 2                    | 7/7 步                                                         |
|      7 | CLI 测试，`ReleaseSafe`，Stage 2               | 104/104 步，34/34 项通过，含 30 个运行时测试和 4 个 Store 测试 |
|      8 | CLI `ReleaseSmall`，Stage 2                    | 75/75 步                                                       |
|      9 | `test-verification`，`ReleaseSafe`，Stage 2    | 72/72 步，公开入口 8/8、枚举 74/74、CLI 20/20                  |
|     10 | `test-backend-publish`，`ReleaseSafe`，Stage 2 | 73/73 步，18/18 项通过                                         |

核验日志无分配泄漏报告，引导和测试均设置了 `ZXC_RESIDENT_GENERATOR=0`，进程检查结果为 `NO_SERVE`。

初次根构建暴露了冻结 seed 的有符号时间戳 ABI，边界转换保留既有 JSON 快照格式。初次 CLI 运行时测试在工作区发现阶段访问了失效的 Store 初始记录。定位到宿主初始化后，将初始记录置于静态存储。无工作区的最小输入和 30 个运行时样例均通过。

补充回归中，`test-function-effects` 通过 40/40 项，`test-native-references-ir` 通过 27/27 项。纯度判断通过生成的值返回入口交付，带 Store 的程序可在零分配下返回拒绝结果。

## 产物清理

全部验收通过后，移除 Wave 122 核验目录和 Wave 123 的 100 个临时文件及目录。清理登记仅保留 `.zig-cache/verification-tmp/wave123/stage2/bin/zxc-bootstrap`。重新核对其 SHA-256 与三阶段记录一致，磁盘剩余约 774 GiB，进程检查为 `NO_SERVE`。工作区交给主控验收与提交。
