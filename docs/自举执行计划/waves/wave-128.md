# Wave 128 自举执行记录（已验收 · 2026-11-29）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                                                        |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 验收 CLI、Compiler 和 Genz 的正向自举，核对生成产物一致性及冷生成性能。                                                                     |
| Data · 证据   | Git 基线 `28a34e488`、Wave 127 Stage 2、Wave 80 性能基线、三阶段产物、三轮交错基准与串行验证日志。                                          |
| Edges · 边界  | 保护 Genz 的 `analysis/uniqueness/atomic`、`analysis/partition`。单文件 Zig 净增上限 50 行，seed 净增上限 0 行，Zig 新增／删除比上限 0.25。 |
| Answer · 验收 | Stage 2 与 Stage 3 二进制和生成文件一致。同源冷 `main` 逐文件一致，CPU 中位数低于 17.59 秒。根构建和六组验证通过后仅保留 Wave 128 Stage 2。 |

## 集成

- CLI 将 Windows 相对路径、RX 收集路径归一化、库发布与退役状态，以及包清单、原生模块别名和归档回执的保留逻辑移入 RX/ZX。Zig 继续通过 libyaml 读取 YAML，并接管文件系统 I/O 和平台对象的边界适配。
- Compiler 的 RX/ZX 接管简写流程、类型发布和约束端口、符号范围、源图导入扫描、Store 初始化器选择、解析缓存判定和链接数据组装。缓存替换计划和证明输出去掉了原有 Store 操作码和逐段提交回调。删除已无调用的常量绑定 seed。
- Genz 在 RX/ZX 中组装调用计划、参数和元组形状、模块前缀及导出、类型工作区列和唯一性回放数据。Zig 宿主借用或接管生成数据。初始引导仍有手写打印器，Memo、Flow 和程序驱动仍有待迁移的逻辑。

```mermaid
flowchart LR
    CLI[CLI RX/ZX 流程] --> Compiler[Compiler RX/ZX 分析与联结]
    Compiler --> Genz[Genz RX/ZX 构造 Zig 语法]
    Genz --> Printer[统一 Zig printer]
    CLI --> Host[原生 I/O 和平台适配]
```

```mermaid
flowchart LR
    Inputs[源码、清单和借用列] --> Plan[RX 调度与 ZX 计算]
    Plan --> Output[调用计划、导出与类型列]
    Output --> Write[生成 Zig]
    Plan --> Reports[缓存替换计划与证明片段]
    Reports --> IO[宿主写入构建缓存及报告]
```

收口修正了 RX 可空请求的分支、跨清单的枚举列借用、名称缓存的可空结果类型和 Genz 工作区列的读法。工作区的可写列分别构造，以免共享同一片存储。根构建还修正了归档入口前缀、YAML 外部声明契约、Windows 字节读取与切片、退役错误分支，以及格式化布局和原生模块的 Zig 接口。

## 治理审计

对比 `28a34e488` 与最终工作区，纳入未跟踪源码。Zig 增删覆盖全部受影响包的非测试文件，包括 Lint 只换一行的列借用修复。

| 指标                                   |                   基线 → Wave 128 |
| -------------------------------------- | --------------------------------: |
| 业务 `.d.zx` 函数声明                  |                           55 → 54 |
| CLI / Compiler / Genz / Core 声明      | 13 / 0 / 6 / 36 → 12 / 0 / 6 / 36 |
| `.d.zx` 文件 / 声明（含 Std）          |               85 / 245 → 85 / 244 |
| `mutable_opaque` 类型 / `opaque` 类型  |                     2 / 1 → 2 / 1 |
| RX `host.*` 调用 / ZX `U32Buffer`      |                     0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）              |            142（112）→ 140（110） |
| RX `<Loop>`（六包 / 含 Lint）          |             248 / 249 → 247 / 248 |
| 授权 setter / 其他 `void` ZX           |                 155 / 0 → 153 / 0 |
| `@ptrCast` / `anyopaque`（含构建源码） |               823 / 59 → 814 / 59 |
| `entries.zig` 注册声明                 |                         639 → 638 |

`mutable_opaque` 字面出现次数仍为 3，Compiler 1、Genz 2。`opaque` 字面出现次数仍为 18，Compiler 1、Genz 14、Core 3。Genz 保有 8 处原子单元读取。CLI 移除了 `relativePathFrom` 的宿主声明。

| 防合并门禁                     |                                                  实测 |
| ------------------------------ | ----------------------------------------------------: |
| 总 Zig 净删行                  | **971**（新增 275、删除 1,246，`TOTAL_ZIG_NET=-971`） |
| 单文件最大 Zig 净增            |                                                 **0** |
| seed Zig 净变                  |                                               **−57** |
| Zig 新增／删除比               |                                        **0.22070626** |
| `@ptrCast` 净变                |                        **−9**（Compiler −5、Genz −4） |
| 新增 Zig 文件 / Store 操作码桥 |                                             **0 / 0** |
| 四类越界新增                   |                                     **0 / 0 / 0 / 0** |
| 受保护路径差异                 |                                                 **0** |

CLI、Compiler 和 Genz 分别净删 138、453、380 行。Core、Pkgs、Std 和 Lint 的净变为 0。跨 Zig 文件核对中，连续五行删增匹配数为 0。唯一确认无调用的生成入口是 `module_exports`，已从 `packages/compiler/build/entries.zig` 注销。其余七个失去 Zig 引用的入口仍有 RX 调用。

## 三阶段自编译

Darwin arm64，Zig 0.17.1，`ReleaseSmall`，四个生成分区。三阶段均通过 **29/29** 步。Stage 1 在 30 秒限时内生成 **10,533** 个 `main` Zig 文件。

| 引导器           | SHA-256                                                            |
| ---------------- | ------------------------------------------------------------------ |
| Wave 127 Stage 2 | `0423817c96dfe1d6d547bc85e0505be3c024e74e52ccf0a348725b6bcb4c9772` |
| Wave 128 Stage 1 | `762d935a1b25ded677d38f4d92d962b23df42cd858601733af3b4efaba83b03d` |
| Wave 128 Stage 2 | `762d935a1b25ded677d38f4d92d962b23df42cd858601733af3b4efaba83b03d` |
| Wave 128 Stage 3 | `762d935a1b25ded677d38f4d92d962b23df42cd858601733af3b4efaba83b03d` |

```mermaid
flowchart LR
    Previous[Wave 127 Stage 2] --> S1[Wave 128 Stage 1]
    S1 --> Smoke[30 秒限时生成 main]
    Smoke --> S2[Wave 128 Stage 2]
    S2 --> S3[Wave 128 Stage 3]
    S1 --> Compare[三阶段二进制与生成 Zig 对照]
    S2 --> Compare
    S3 --> Compare
```

每个阶段使用同一组清单、独立空输出和函数缓存生成 **14,718** 个 Zig 文件，三个阶段逐字节一致。包含 `main` 10,533、`execution` 3,683、`collections` 72、`constant_seed` 28、`growth` 172、`host` 200、`partition_seed` 14、`snapshot_seed` 15，以及标准 ABI 1 个。

## 冷 `main` 基准

Wave 127 与 Wave 128 Stage 2 使用同一份 Wave 128 四分区清单，按 127、128 的顺序交错跑三轮。每次运行前清空输出和函数缓存。总 CPU 中位数按每轮用户和系统 CPU 之和计算。

| 轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| ---: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|    1 | Wave 127 |       4.72 |          14.60 |           2.77 |        17.37 | 1,717,141,504 |
|    1 | Wave 128 |       4.65 |          14.42 |           2.86 |        17.28 | 1,717,764,096 |
|    2 | Wave 127 |       4.59 |          14.45 |           2.59 |        17.04 | 1,713,143,808 |
|    2 | Wave 128 |       4.54 |          14.42 |           2.60 |        17.02 | 1,715,208,192 |
|    3 | Wave 127 |       4.63 |          14.55 |           2.65 |        17.20 | 1,715,535,872 |
|    3 | Wave 128 |       4.53 |          14.35 |           2.66 |        17.01 | 1,718,009,856 |

| 对照              | 墙钟 / CPU 中位数（秒） | 峰值 RSS 中位数（B） | Wave 128 墙钟 / CPU 差值（秒） |
| ----------------- | ----------------------: | -------------------: | -----------------------------: |
| Wave 128          |        **4.54 / 17.02** |    **1,717,764,096** |                              — |
| Wave 127 同源对照 |            4.63 / 17.20 |        1,715,535,872 |                  −0.09 / −0.18 |
| Wave 127 历史记录 |            4.71 / 17.34 |        1,668,546,560 |                  −0.17 / −0.32 |
| Wave 80 固定基线  |            3.01 / 14.59 |                    — |                  +1.53 / +2.43 |

Wave 128 距 17.59 秒 CPU 上限有 **0.57 秒**，三轮单独对照的墙钟与 CPU 均未回退。峰值 RSS 中位数比同源 Wave 127 高 **2,228,224 B**。

排除 `.zxc-inputs` 后，三轮均为 **PARITY_EXACT**。每轮 `main` 的 **10,533** 个 Zig 文件逐字节一致，其中 `original/` 规范模块 **4,321** 个。两版每轮的 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain` 和 `uniqueness_memo_write` 均使用 `callValue`。

## 静态检查与串行回归

`git diff --check` 通过。对全部修改或新增的 Zig 文件执行 `zig ast-check`，**38/38** 通过。旧 CLI 与新 ReleaseSmall CLI 分别对全部修改或新增的 RX/ZX 文件做格式和 lint 检查，各 **109/109** 通过。

|   顺序 | 范围                                                             | 结果                                               |
| -----: | ---------------------------------------------------------------- | -------------------------------------------------- |
| 根构建 | `zig build`                                                      | 86/86 步                                           |
|      1 | Compiler ReleaseSafe，空 `stage0`，安装及 `test bootstrap-lexer` | 安装 41/41 步，测试及词法入口 47/47 步，372/372 项 |
|      2 | Compiler 测试，ReleaseSafe，Stage 2，四分区                      | 33/33 步，372/372 项                               |
|      3 | Pkgs ReleaseSafe，Stage 2，四分区                                | 7/7 步                                             |
|      4 | CLI 测试，ReleaseSafe，Stage 2，四分区                           | 104/104 步，34/34 项，0 泄漏                       |
|      5 | CLI ReleaseSmall，Stage 2，四分区                                | 75/75 步，格式和 lint 各 109/109                   |
|      6 | `test-verification`，ReleaseSafe，Stage 2，默认分区              | 72/72 步，公开入口 8/8、枚举 74/74、CLI 场景 20/20 |

空 `stage0` 的 372 项测试在同一份最终源码上实际执行，复验命中缓存。空 `stage0` 与 Stage 2 安装出的 `bootstrap/lexer.zig` 均为 **487 字节**，逐字节一致，SHA-256 为 `94b74932a1a437b61bc2d921caa1fce76f02a7a93891afba7d9c467ebbd98d95`。Pkgs 的 `test` 目标返回 `no such step: test`，按执行规则运行其正式构建。全程设置 `ZXC_RESIDENT_GENERATOR=0`，各组检查未报告泄漏，结束时确认 `NO_SERVE`。

## 产物与交接

前五步全部通过后，复核 Wave 127 Stage 2 的原始哈希，清理 `wave127`、`wave128-w1-rx` 和 Wave 128 临时产物。保留清单仅登记 `.zig-cache/verification-tmp/wave128/stage2/bin/zxc-bootstrap`。清理后复核该文件的 SHA-256 和可执行权限，再确认 `NO_SERVE`。

本波验收覆盖 Darwin arm64。构建日志和逐文件对照记录位于 `/tmp/codex-executor-runs/20261129-125824-96550/verification`。
