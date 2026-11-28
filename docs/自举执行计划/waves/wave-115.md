# Wave 115 自举执行记录（已验收 · 2026-11-28）

> 返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                          |
| ------------- | --------------------------------------------------------------------------------------------- |
| Intent · 目标 | 集成 Wave 115 的并行迁移，注销无调用方的生成入口，用同一套门禁验证自举。                      |
| Data · 证据   | 基线 `afb1e22b0`、Wave 114 Stage 2、Compiler 构建生成的清单、Wave 80 固定性能基线。           |
| Edges · 边界  | RX 控制流程和授权，ZX 计算字段与语句行，Store 提交跨调用状态。宿主保留原生存储与 I/O 的适配。 |
| Answer · 验收 | 五类治理审计、三阶段构建、逐文件生成比对、三轮交替冷基准和六套串行验证通过后固定 Stage 2。    |

## 集成

- Genz 用 `binding_columns.zx` 生成类型化的绑定行和变量列。RX 在调用点显式执行追加。仍依靠原生序列的 ZX 降低路径复用同一组列值和已有发布接口。删除 `append_binding.zx` 的未授权写入包装。
- Compiler 注销 46 个无生成调用方的入口。RX 模块继续直接调用复用的实现。外部签名复用解析器已经产生的类型顺序。工件根选择保留正文与类型记录的区别。
- 修复 Compiler 与 Lint 生成模块的直接接线。把常量列接到同一 `memory` 借用类型，将默认类型和预览容量常量放在实际消费的 ZX 步骤。RX 保留混合项目的调度和队列，Store 提交明确携带依赖的现行值。

```mermaid
flowchart LR
    RX["RX 编排"] --> ZX["ZX 生成行与计划"]
    ZX --> Store["Store 提交"]
    Store --> Host["宿主存储与 I/O"]
    ZX --> Gen["生成 Zig"]
```

## 治理审计

| 指标             |     CLI | Compiler |   Genz |  Core | Pkgs |     Std |    合计 |
| ---------------- | ------: | -------: | -----: | ----: | ---: | ------: | ------: |
| `mutable_opaque` |     0→0 |      0→0 |    3→3 |   0→0 |  0→0 |     0→0 |     3→3 |
| `opaque`         |   35→35 |      3→3 |    0→0 | 18→16 |  0→0 |     0→0 |   56→54 |
| `.d.zx` 函数声明 | 289→277 |      8→8 | 109→84 | 89→86 |  0→0 | 190→190 | 685→645 |
| RX `host.*`      |     0→0 |      3→3 |    0→0 |   0→0 |  0→0 |     0→0 |     3→3 |
| `.store.rx`      |   16→17 |    57→57 |  12→13 |   0→0 |  1→1 |     0→0 |   86→88 |
| 授权的 `void` ZX |   21→22 |    50→50 |  21→23 |   0→0 |  1→1 |     0→0 |   93→96 |
| RX `<Loop>`      |   70→70 |    91→91 |  40→41 |   0→0 |  0→0 |     0→0 | 201→202 |

业务 `.d.zx` 函数声明为 **495→455**，非 CLI Store 为 **70→71**。内存写、列写、非 setter `void` ZX、标准库越界、手动 Arena 操作、RX `memory.*`、`zig:*` 导入及 `U32Buffer` 均为 **0→0**。Genz 原有的 8 处原子读取和保护目录差异核查通过。

删除手写 Zig 文件 **149** 个，分别为 CLI **13**、Compiler **101**、Genz **16**、Core **1**、Pkgs **5**、Lint **13**、Std **0**。

## 三阶段自编译与生成比对

Wave 114 Stage 2 的 SHA-256 为 `f480c34f3a9aed8ae5500ad4ffa43b6dc28d10f1ce892403cd6eb86e2c0eb942`。Wave 115 三阶段均使用 ReleaseSmall 四分区并完成了 **30/30** 步，三者 SHA-256 均为 `508d6cf0bbafcf8b429dba1e85f936c5b9e63dbdebb757c2d387724c7de3bd33`。Stage 2 和 Stage 3 的逐字节比较通过。

Stage 1 在 Stage 2 开始前通过限时 30 秒的 `main` 冷探活，实际用时 **5.51 秒**，峰值 RSS **1,707,327,488 字节**。Stage 2 构建用时 **67.70 秒**，峰值 RSS **2,449,145,856 字节**。构建时的 RSS 包含 Zig 后端编译进程，冷生成的对照数据见下表。

```mermaid
flowchart LR
    B["Wave 114 Stage 2"] --> S1["Wave 115 Stage 1"]
    S1 --> Smoke["限时 main 探活"] --> S2["Stage 2"] --> S3["Stage 3"]
    S1 --> Generated["逐文件比对"]
    S2 --> Generated
    S2 --> Binary["逐字节比对"]
    S3 --> Binary
```

Stage 1 与 Stage 2 的 `main` **10,768/10,768** 个生成文件路径和 SHA-256 相同。其余八份构建清单及标准 ABI 另外核对 **3,891/3,891** 个文件。合计 **14,659/14,659 PARITY_EXACT**，排除 `.zxc-inputs`。同一 Wave 115 `main` 清单由 Wave 114 与 Wave 115 Stage 2 生成的文件也逐一一致。

## 冷基准

Darwin arm64，Zig 0.17.1。两套 ReleaseSmall Stage 2 都使用四分区和空的输出、缓存目录，六次生成均无复用。`main` 清单 SHA-256 为 `eeb82d5bf38182b5d2a67b03e937a3de5f03cb43a18cc5c07c6b0bd9826be535`。

|   轮次 | 先运行   | Wave 114 墙钟 / CPU（秒） | Wave 115 墙钟 / CPU（秒） |   Wave 114 / 115 峰值 RSS（字节） |
| -----: | -------- | ------------------------: | ------------------------: | --------------------------------: |
|      1 | Wave 114 |              4.39 / 15.55 |              4.34 / 15.57 |     1,685,028,864 / 1,702,838,272 |
|      2 | Wave 115 |              4.36 / 15.54 |              4.32 / 15.58 |     1,685,651,456 / 1,706,606,592 |
|      3 | Wave 114 |              4.36 / 15.58 |              4.39 / 15.71 |     1,653,030,912 / 1,706,655,744 |
| 中位数 |          |          **4.36 / 15.55** |          **4.34 / 15.58** | **1,685,028,864 / 1,706,606,592** |

同轮中位数墙钟减少 **0.02 秒**，CPU 增加 **0.03 秒**，RSS 增加 **21,577,728 字节（20.58 MiB，1.28%）**。相对 Wave 114 留档值，墙钟增加 **0.01 秒**，CPU 减少 **0.01 秒**，RSS 增加 **70,631,424 字节（67.36 MiB，4.32%）**。相对 Wave 80 固定基线，墙钟和 CPU 分别增加 **1.33 秒**和 **0.99 秒**。时间均在门限内。

## 静态检查与串行验证

`git diff --check` 通过。`zig ast-check` 通过 **268/268**。最终 ReleaseSmall CLI 对变更的 RX/ZX 文件逐个运行 `zxc fmt --check` 和 `zxc lint`，各通过 **514/514**。

| 顺序 | 目录                | 命令                                                                                | 结果                                      |
| ---: | ------------------- | ----------------------------------------------------------------------------------- | ----------------------------------------- |
|    1 | `packages/compiler` | `zig build -Doptimize=ReleaseSafe -Dstage0=""`                                      | 42/42 步                                  |
|    2 | `packages/compiler` | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 34/34 步，372/372 项                      |
|    3 | `packages/pkgs`     | `zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"`      | 7/7 步                                    |
|    4 | `packages/cli`      | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 105/105 步，运行时 30/30，Store 4/4       |
|    5 | `packages/cli`      | `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0="$STAGE2"`     | 76/76 步                                  |
|    6 | `packages/test`     | `zig build test-verification -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`             | 72/72 步，公开 8/8、枚举 74/74、CLI 20/20 |

已扫描测试日志，泄漏报告数为 **0**。`packages/cli/zig-out/bin/zxc` 已更新，可供提交钩子使用，SHA-256 为 `120728a5ee1a41a5333e46df01b1e006a6f13581958af730aacadc88dbb46f03`。

## 产物交接

初始 seed 的声明结构兼容性修复后，重新执行 Stage 2 构建，三阶段哈希与 Stage 2、Stage 3 的逐字节结果均得到复核。

`.zig-cache/.cleanup-keep` 仅登记 `.zig-cache/verification-tmp/wave115/stage2/bin/zxc-bootstrap`。完成固定记录更新后删除 Wave 114 和 Wave 115 的临时目录。清理脚本预览和实际运行均已完成，额外释放 **3.50 GiB**。清理后复核引导器 SHA-256、CLI 执行权限和进程状态，结果为 **NO_SERVE**。
