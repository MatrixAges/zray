# Wave 119 自举执行记录（已验收 · 2026-11-28）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                                 |
| ------------- | -------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 集成 Wave 119 的跨包迁移，核验引导器、性能与全仓行为。                                                               |
| Data · 证据   | 基线 `02410a3c6`、固定的 Wave 118 Stage 2、同一份四分区 `main` 清单、Wave 80 性能基线和串行测试日志。                |
| Edges · 边界  | RX 保留编排和 Store 授权，ZX 计算类型化结果。复用已有平台调用及借用存储。唯一性原子与分区目录保持基线。              |
| Answer · 验收 | 静态检查、治理审计、三阶段构建、冷基准、根目录默认构建和 10 项标准套件均通过。根测试的三处段错误已在 Wave 118 复现。 |

## 跨包集成

- CLI 注册 `poll_snapshot`、`snapshot_index`、`backend_dependency_roots` 和 `native_build_host_target`，并补齐 `core/bytes/index/{claim,model}`。核对 Zig 调用后注销 7 个过期 CLI 入口、18 个 Compiler 入口及失去调用方的原生注册。
- 显式对齐 RX 与 ZX 的可空值、集合索引、结构体 ABI 和 AST 发布返回值。迭代与聚合传递借用列及有效范围。保留仍被调用的文件系统缓存和操作数观察接口，复用原有实现。
- 各 Compiler 实例使用自己的生成版 Core 模块，CLI、Lint 或前端复用所属实例。根构建同时配置零分区与四分区的编译器时，两者的生成导入不再写入同一个 Core 模块。

```mermaid
flowchart LR
    CLI[CLI 与包管理] --> RX[RX 处理阶段和 Store 授权]
    Compiler[Compiler 和 Genz] --> RX
    RX --> ZX[ZX 类型化计算]
    ZX --> Rows[借用的 IR 与 AST 列]
    Rows --> Printer[统一 Zig 打印器]
    RX --> Native[平台 I/O 与原生 ABI]
```

## 治理审计

基线 `02410a3c6` 对工作树，源码统计排除测试和示例。

| 指标                   |     CLI | Compiler |    Genz |  Core | Pkgs |     Std | Lint |    合计 |
| ---------------------- | ------: | -------: | ------: | ----: | ---: | ------: | ---: | ------: |
| 删除的 Zig 路径        |      18 |       24 |      32 |     0 |    0 |       0 |    0 |      74 |
| `.d.zx` 文件           |   24→24 |     16→9 |   23→23 | 14→14 |  0→0 |   23→23 |  0→0 |  100→93 |
| `.d.zx` 函数声明       | 252→230 |      7→2 |   44→18 | 81→69 |  0→0 | 190→190 |  0→0 | 574→509 |
| `opaque`               |   27→22 |      3→0 |     0→0 |  10→6 |  0→0 |     0→0 |  0→0 |   40→28 |
| `mutable_opaque`       |     0→0 |      0→0 |     2→2 |   0→0 |  0→0 |     0→0 |  0→0 |     2→2 |
| `.store.rx`            |   19→25 |    58→61 |   21→24 |   0→0 |  1→1 |     0→0 |  0→0 |  99→111 |
| RX `<Loop>`            |   73→75 |    93→95 |   42→47 |   0→0 |  0→0 |     0→0 |  1→1 | 209→218 |
| RX `fn="host.*"`       |     0→0 |      3→0 |     0→0 |   0→0 |  0→0 |     0→0 |  0→0 |     3→0 |
| 授权的 `void` ZX       |   24→29 |    51→54 |   33→37 |   0→0 |  1→1 |     0→0 |  0→0 | 109→121 |
| 非 setter 的 `void` ZX |     0→0 |      0→0 |     0→0 |   0→0 |  0→0 |     0→0 |  0→0 |     0→0 |
| `src` 非 seed Zig      | 133→115 |  306→284 | 235→203 | 46→46 |  2→2 |   87→87 |  2→2 | 811→739 |
| `src` seed Zig         |     0→0 |    85→84 | 125→125 |   0→0 |  0→0 |     0→0 |  0→0 | 210→209 |

业务 `.d.zx` 声明 384→319，非 CLI Store 80→86。`src` 下按 `seed`、`bootstrap` 目录及 `seed.zig`、`seed_*.zig`、`*_seed.zig` 路径区分 seed。构建脚本和 `src` 外的快照不计入最后两行。

`memory.write*`、列写逃生口、低层原子原语、手动 Arena、RX `memory.*`、`zig:*`、`packages/std` 句柄及原子导出、`U32Buffer` 均零新增。Genz 的 8 处存量 `loadAtomicCell` 未增加。`packages/genz/src/analysis/{uniqueness/atomic,partition}` 的跟踪文件和未跟踪路径均无变动。

## 三阶段自举和冷 seed

Darwin arm64，Zig 0.17.1，`ReleaseSmall`，四个生成分区。Stage 1、2、3 各通过 **29/29** 步。Stage 1 先在 30 秒限时内完成 `main` 探活，生成 **10,600** 个 Zig 文件。

```mermaid
flowchart LR
    S0[固定的 Wave 118 Stage 2] --> S1[Wave 119 Stage 1]
    S1 --> Smoke[单清单限时探活]
    Smoke --> S2[Wave 119 Stage 2]
    S2 --> S3[Wave 119 Stage 3]
    S2 --> Parity[逐字节比对]
    S3 --> Parity
```

Stage 1、2、3 的 SHA-256 均为 `054954d1960718f5da94236c5c6eaba005c90786a068b51ba59ff16ead9e3ee6`。Stage 2 和 Stage 3 的独立生成结果 **`PARITY_EXACT 14419`**，排除 `.zxc-inputs`。`main` 10,600、`collections` 72、`constant_seed` 28、`execution` 3,315、`growth` 175、`host` 199、`partition_seed` 14、`snapshot_seed` 15、标准 ABI 1。

冷 `-Dstage0=""` 使用空本地构建缓存编译 `generate-parser`，ReleaseSafe seed 构建通过 **41/41** 步。

## 冷基准

两代引导器使用同一份四分区 `main` 清单，SHA-256 为 `19b4e0cb3b4d96aeae91bef999480eda0e08ceb6abdad4ed605de64dcc39f5c8`。六次运行的输出和函数缓存均从空目录开始。CPU 取每轮 user 与 sys 之和。

|   轮次 | 先运行   | Wave 118 墙钟 / user / sys / CPU（秒） | Wave 119 墙钟 / user / sys / CPU（秒） | Wave 118 / 119 峰值 RSS（字节） |
| -----: | -------- | -------------------------------------: | -------------------------------------: | ------------------------------: |
|      1 | Wave 118 |            4.41 / 13.56 / 2.64 / 16.20 |            4.46 / 13.74 / 2.71 / 16.45 |   1,567,113,216 / 1,556,316,160 |
|      2 | Wave 119 |            4.43 / 13.62 / 2.71 / 16.33 |            4.44 / 13.71 / 2.72 / 16.43 |   1,562,099,712 / 1,559,314,432 |
|      3 | Wave 118 |            4.47 / 13.63 / 2.77 / 16.40 |            4.45 / 13.72 / 2.75 / 16.47 |   1,565,245,440 / 1,560,084,480 |
| 中位数 |          |            4.43 / 13.62 / 2.71 / 16.33 |            4.45 / 13.72 / 2.72 / 16.45 |   1,565,245,440 / 1,559,314,432 |

同清单墙钟 **+0.02 秒**、CPU **+0.12 秒**，RSS 中位数 **-5,931,008 B**。对照 Wave 118 历史中位数 `4.47 / 16.35 秒`，墙钟 **-0.02 秒**、CPU **+0.10 秒**。相对 Wave 80 固定基线 `3.01 / 14.59 秒`，墙钟 **+1.44 秒**、CPU **+1.86 秒**。单波和累计门限均通过。两代六次运行的 **10,600** 个生成文件均逐字节一致。 [Wave 80 固定基线](wave-076-080.md)

## 静态检查与串行回归

最终 CLI 的 `zxc fmt --write`、`zxc fmt --check`、`zxc lint` 各通过 **845/845**。`zig ast-check` **207/207**，`git diff --check` 通过。

根目录默认 `zig build` 通过 **86/86** 步。10 项标准套件全部通过，测试日志的泄漏报告数为 **0**。`STAGE2` 指向 Wave 119 的固定引导器。

| 序号 | 目录                | 命令                                                                                | 验收结果                                  |
| ---: | ------------------- | ----------------------------------------------------------------------------------- | ----------------------------------------- |
|    1 | `packages/core`     | `zig build -Doptimize=ReleaseSafe`                                                  | 1/1 步                                    |
|    2 | `packages/genz`     | `zig build -Doptimize=ReleaseSafe`                                                  | 5/5 步                                    |
|    3 | `packages/lint`     | `zig build -Doptimize=ReleaseSafe -Dseed=true`                                      | 5/5 步                                    |
|    4 | `packages/compiler` | `zig build -Doptimize=ReleaseSafe -Dstage0=""`                                      | 41/41 步                                  |
|    5 | `packages/compiler` | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 33/33 步，372/372 项                      |
|    6 | `packages/pkgs`     | `zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"`      | 7/7 步                                    |
|    7 | `packages/cli`      | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 104/104 步，34/34 项                      |
|    8 | `packages/cli`      | `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0="$STAGE2"`     | 75/75 步                                  |
|    9 | `packages/test`     | `zig build test-verification -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`             | 71/71 步，公开 8/8、枚举 74/74、CLI 20/20 |
|   10 | `packages/test`     | `zig build test-backend-publish -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`          | 72/72 步，18/18 项                        |

### 默认根测试的 A/B 对照

默认 `zig build test` 在 15 分钟后退出 `124`。以下探针均用 Darwin arm64 的 Zig 0.17.1、`ReleaseSafe` 和同一套已有测试源。Wave 118 取 `02410a3c6` 的源码和 SHA-256 为 `250dbf98337e9446f1bbe15a44eeed075115235849b3c3d67d3beecee78deaa3` 的 Stage 2。直接复跑时移除 `--listen=-`，生成二进制并跳过运行测试。

| 编译目标                                                               | Wave 118                                                                | Wave 119                                                                                                |
| ---------------------------------------------------------------------- | ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| `test-rx-formatting` 中的 `tests/formatting/rx/allocation_test.zig`    | 固定 Stage 2，`zig test` 直接退出 `-11`                                 | 默认根测试参数，`zig test` 直接退出 `-11`                                                               |
| `compile-value-return` 的 `tests/collections/value_return/compile.zig` | 固定 Stage 2，`zig build-exe` 直接退出 `-11`                            | 默认根测试参数，`zig build-exe` 直接退出 `-11`                                                          |
| 根 `compile test` 的 `packages/compiler/tests/rx/root.zig`             | 单独配置原目标并要求生成二进制，固定 Stage 2 和空 seed 均报告 `SIGSEGV` | 默认根测试参数直接退出 `-11`。与 Wave 118 使用同样的隔离步骤时，固定 Stage 2 和空 seed 均报告 `SIGSEGV` |

Wave 118 在保留整个根构建配置时，根 RX 测试先遇到 `zxc_standard` 和 `lexical_path` 重复注册。隔离时，在临时源码树为原有 `rx_tests` 注册独立目标，通过 `getEmittedBin()` 请求输出，再以 `-j1` 单独运行该目标。两波在仅做语义检查时均通过，实际输出二进制时均发生段错误。三处段错误均可追溯到 Wave 118。

Wave 118 CLI 还复现了 `test-runtime` 的两处样式拒绝、集合测试清单过期、Gateway 返回 `404`、独立工具链缓存缺少预期标记，以及 URL 库发布 `InvalidNativeModule`。这些结果独立于通过的 10 项标准套件。

## 产物交接

10 项标准套件通过，三处段错误均在 Wave 118 复现。按清理预览移除 `.zig-cache/verification-tmp/wave118` 和 Wave 119 的 65 项临时产物，合计释放 **5.78 GiB**。

`.zig-cache/.cleanup-keep` 仅登记 `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/wave119/stage2/bin/zxc-bootstrap`。清理后复核 Stage 2 的 SHA-256 为 `054954d1960718f5da94236c5c6eaba005c90786a068b51ba59ff16ead9e3ee6`，进程检查为 `NO_SERVE`。
