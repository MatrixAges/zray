# Wave 129 自举执行记录（已验收 · 2026-11-29）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                                                          |
| ------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 验收 CLI、Pkgs、Compiler、Genz、Core 和 Lint 的正向自举。                                                                                     |
| Data · 证据   | Git 基线 `4008f14de`、Wave 128 Stage 2、固定的 Wave 80 时间基线、三阶段生成物、交错冷基准与串行回归日志。                                     |
| Edges · 边界  | Genz 的 `analysis/uniqueness/atomic` 和 `analysis/partition` 保持原样。单文件 Zig 净增上限 50 行，seed 净增上限 0 行，新增／删除比上限 0.25。 |
| Answer · 验收 | 三阶段生成物逐字节一致。同源冷 `main` 逐文件一致，CPU 中位数低于 17.59 秒。根构建和六组验证通过后，仅保留本波 Stage 2 引导器。                |

## 集成

- CLI 和 Pkgs 在 RX/ZX 中解析并校验锁文件与注册表，选择版本及工作区目标，遍历依赖边，组装安装和缓存流程的输入。CLI 同时把编译、库分析、源码发现和语义 lint 的初始状态交给 ZX。文件读取、归档解包和进程调用仍通过原生 I/O 边界。
- Compiler 将求解器反例的来源、位置、类型及绑定序列化交给 ZX，RX 串联证据构建与求解，Zig 保留原生求解器交互及 IR 编码。并行任务捕获改为借用源列。Gateway、库发布、输出与初始化器仍使用基线的 RX 编排。
- Genz 在构造 RX 中依次选择类型策略、捕获构造所需的表达式并准备目标类型，从而移除快照 Store 和 Zig 回调。ABI 类型与状态类型在同一 RX 流程中构建，ZX 直接产出调用策略和回放结果，Zig 借用或接管列数据。
- Core 在 ZX 中遍历保留类型并校验列范围。Lint 将条件宽度、循环后缀和命名诊断规则交给 RX/ZX。

```mermaid
flowchart LR
    CLI[CLI RX 命令流程] --> Pkgs[Pkgs ZX 校验和依赖规则]
    CLI --> Compiler[Compiler RX/ZX 分析与验证]
    Compiler --> Genz[Genz RX/ZX 构造 Zig 语法]
    Genz --> Printer[统一 Zig printer]
    CLI --> IO[原生文件和进程 I/O]
```

```mermaid
flowchart LR
    Input[源文件、锁文件和注册表字节] --> Parse[RX 解码流程与 ZX 校验]
    Parse --> Plan[依赖边、工作区目标和构建输入]
    Plan --> Emit[ZX 构造类型、调用和语法数据]
    Emit --> Output[生成 Zig]
    Plan --> Evidence[ZX 编码求解证据]
    Evidence --> Solver[原生求解器]
```

收口注册了 `core/expression_table/header`，对齐迭代构造参数和生成的类型列。CLI 清单补齐锁文件容量依赖，锁文件和注册表的 RX 分支先确认解码结果存在再访问字段。JSON 匹配分支补齐可空类型，项目作用域复用新的依赖边读取函数。

## 治理审计

基线为 `4008f14de`。Zig 增删计入 Lint，声明和文件计数包含未跟踪源码。

| 指标                                   |                  基线 → Wave 129 |
| -------------------------------------- | -------------------------------: |
| 业务 `.d.zx` 函数声明                  |                          54 → 51 |
| CLI / Compiler / Genz / Core 声明      | 12 / 0 / 6 / 36 → 9 / 0 / 6 / 36 |
| `.d.zx` 文件 / 函数声明（含 Std）      |              85 / 244 → 83 / 241 |
| `mutable_opaque` 类型 / `opaque` 类型  |                    2 / 1 → 2 / 1 |
| RX `host.*` 调用 / ZX `U32Buffer`      |                    0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）              |           140（110）→ 139（109） |
| 授权 setter / 其他 `void` ZX           |                153 / 0 → 152 / 0 |
| `@ptrCast` / `anyopaque`（含构建源码） |              814 / 59 → 773 / 59 |
| `entries.zig` 注册声明                 |                        638 → 637 |

`mutable_opaque` 的字面出现次数为 3，Compiler 1、Genz 2。`opaque` 的字面出现次数为 18，Compiler 1、Genz 14、Core 3。Genz 保有 8 处原子单元读取。

| 防合并门禁                                   |                                                      实测 |
| -------------------------------------------- | --------------------------------------------------------: |
| 总 Zig 净删行                                |                         **1,291**（新增 300、删除 1,591） |
| 单文件最大 Zig 净增                          |                             **1**（注册新表达式读取模块） |
| seed Zig 净变                                |                                                     **0** |
| Zig 新增／删除比                             |                                            **0.18856065** |
| `@ptrCast` 净变                              | **−41** 个出现位置，涉及行数 **−38**（增 3 行、删 41 行） |
| 新增 Zig 文件 / Store 操作码桥 / RX 编排回退 |                                             **0 / 0 / 0** |
| 四类越界新增                                 |                                         **0 / 0 / 0 / 0** |
| 受保护路径差异                               |                                                     **0** |

CLI、Compiler、Genz、Pkgs、Lint 的 Zig 分别净删 408、39、207、612、25 行。Core 和 Std 的净变为 0。跨 Zig 文件的连续五行删增匹配数为 0。`lowering_workspace_abi` 已注销，状态类型构建仍由 ABI 定义 RX 调用。

## 三阶段自编译

Darwin arm64，Zig 0.17.1，`ReleaseSmall`，四个生成分区。三个构建阶段各 **29/29** 步通过。Stage 1 在 30 秒限时内生成 **10,538** 个 `main` 文件。

| 引导器           | SHA-256                                                            |
| ---------------- | ------------------------------------------------------------------ |
| Wave 128 Stage 2 | `762d935a1b25ded677d38f4d92d962b23df42cd858601733af3b4efaba83b03d` |
| Wave 129 Stage 1 | `03a969e1b0bc97706e98596104b3eb9b651fc26400211fa6ea472202032bab6b` |
| Wave 129 Stage 2 | `03a969e1b0bc97706e98596104b3eb9b651fc26400211fa6ea472202032bab6b` |
| Wave 129 Stage 3 | `03a969e1b0bc97706e98596104b3eb9b651fc26400211fa6ea472202032bab6b` |

每阶段在独立输出和函数缓存中生成 **14,740** 个 Zig 文件，逐字节一致。各清单计数为 `main` 10,538、`execution` 3,700、`collections` 72、`constant_seed` 28、`growth` 172、`host` 200、`partition_seed` 14、`snapshot_seed` 15，另有标准 ABI 1 个。

## 冷 `main` 基准

两版 Stage 2 使用同一份 Wave 129 四分区清单。每轮按 Wave 128、Wave 129 排列，运行前分别清空生成目录和函数缓存。CPU 总时长以每轮的用户和系统 CPU 之和计算。

| 轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| ---: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|    1 | Wave 128 |       4.55 |          14.45 |           2.69 |        17.14 | 1,673,297,920 |
|    1 | Wave 129 |       4.53 |          14.38 |           2.68 |        17.06 | 1,670,955,008 |
|    2 | Wave 128 |       4.56 |          14.51 |           2.71 |        17.22 | 1,662,222,336 |
|    2 | Wave 129 |       4.59 |          14.45 |           2.73 |        17.18 | 1,673,035,776 |
|    3 | Wave 128 |       4.54 |          14.42 |           2.67 |        17.09 | 1,657,356,288 |
|    3 | Wave 129 |       4.60 |          14.46 |           2.70 |        17.16 | 1,671,184,384 |

| 对照              | 墙钟 / CPU 中位数（秒） | 峰值 RSS 中位数（B） | Wave 129 墙钟 / CPU 差值（秒） |
| ----------------- | ----------------------: | -------------------: | -----------------------------: |
| Wave 129          |        **4.59 / 17.16** |    **1,671,184,384** |                              — |
| Wave 128 同源对照 |            4.55 / 17.14 |        1,662,222,336 |                  +0.04 / +0.02 |
| Wave 128 历史记录 |            4.54 / 17.02 |        1,717,764,096 |                  +0.05 / +0.14 |
| Wave 80 固定基线  |            3.01 / 14.59 |                    — |                  +1.58 / +2.57 |

Wave 129 距 CPU 上限 **0.43 秒**。两版三轮均为 **PARITY_EXACT**，每轮 `main` 的 **10,538** 个 Zig 文件逐字节一致，包括 **4,323** 个 `original/` 规范模块，排除 `.zxc-inputs`。按相对路径排序后汇总文件内容哈希，`main` 目录 SHA-256 为 `2ffe152006f6dcf9d97b5776da92ce2635e94d1d95e7b6275a7f255385000edf`。两版每轮的 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain`、`uniqueness_memo_write` 均通过 `callValue` 检查。

## 静态检查与串行回归

`git diff --check` 通过。全部 39 个修改 Zig 文件通过 `zig ast-check`。验收前的 CLI 和本波 ReleaseSmall CLI 对全部 224 个修改或新增 RX/ZX 文件逐一检查，格式与 lint 各 224/224。

| 顺序               | 范围                                                      | 结果                                               |
| ------------------ | --------------------------------------------------------- | -------------------------------------------------- |
| 根构建             | `zig build`                                               | 86/86 步                                           |
| 1 · 安装           | Compiler ReleaseSafe，空 `stage0`                         | 41/41 步                                           |
| 1 · 测试与词法入口 | Compiler ReleaseSafe，空 `stage0`，`test bootstrap-lexer` | 47/47 步，372/372 项                               |
| 2                  | Compiler 测试，ReleaseSafe，Stage 2，四分区               | 33/33 步，372/372 项                               |
| 3                  | Pkgs 构建，ReleaseSafe，Stage 2，四分区                   | 7/7 步                                             |
| 4                  | CLI 测试，ReleaseSafe，Stage 2，四分区                    | 104/104 步，34/34 项，0 泄漏                       |
| 5                  | CLI 构建，ReleaseSmall，Stage 2，四分区                   | 75/75 步，逐文件格式与 lint 各 224/224             |
| 6                  | `test-verification`，ReleaseSafe，Stage 2，默认分区       | 72/72 步，公开入口 8/8、枚举 74/74、CLI 场景 20/20 |

空 `stage0` 和 Stage 2 分别安装的 `bootstrap/lexer.zig` 均为 **487 字节**，逐字节一致。SHA-256 为 `94b74932a1a437b61bc2d921caa1fce76f02a7a93891afba7d9c467ebbd98d95`。Pkgs 的构建只定义安装目标，因此执行包构建。全程设置 `ZXC_RESIDENT_GENERATOR=0`，结束时确认 `NO_SERVE`。

## 产物与交接

前五步通过后，清理了 Wave 128 与 Wave 129 临时目录。保留清单只登记 `.zig-cache/verification-tmp/wave129/stage2/bin/zxc-bootstrap`。清理后复核其 SHA-256、可执行权限和 `NO_SERVE`。

验收覆盖 Darwin arm64。构建、治理审计和基准日志保存在 `/tmp/codex-executor-runs/20261129-143421-22893/verification`。
