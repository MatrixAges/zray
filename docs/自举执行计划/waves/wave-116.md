# Wave 116 自举执行记录（已验收 · 2026-11-28）

> 返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                             |
| ------------- | ---------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 集成 Wave 116 的并行迁移，退出无调用方的生成入口，并交接可复用的引导器。                                         |
| Data · 证据   | 基线 `d3caa6dda`、Wave 115 Stage 2、同一份 `main` 清单、Wave 80 固定性能基线和串行验证日志。                     |
| Edges · 边界  | RX 保留流程与状态授权，ZX 计算类型化数据，宿主负责原生存储、资源生命周期和 I/O。分区和唯一性原子目录以基线为准。 |
| Answer · 验收 | 五类越界审计、三阶段自编译、逐文件生成比对、交替冷基准和串行验证通过后固定 Stage 2。                             |

## 集成

- Genz 改用类型化语句范围，移除 `AstSequence`。排序形参、任务捕获、转换成员和循环快照通过 RX 与 Store 交接。宿主交换语句缓冲区的归属，保留已借出的范围，直到 RX 收集完毕。将仍在使用的 `collectAstStatements` 和 `publishAstStatementBatch` 合并到 `write.d.zx`，移除单独的声明文件及构建登记。
- Compiler 把模块注册游标、约束推进和调用准备交给 RX/ZX。补齐 Store 的上一步类型字段，使读取函数和宿主快照使用同一份布局。保留分区生成路径，并恢复受保护目录的基线内容。
- CLI 的路径观察、归档校验、临时目录和发布准备使用独立的输入和结果。Core 共享文本列的借用描述，合并列表保留路径。
- 核对生成入口的调用方后注销 11 项。Genz 为 `state_locals_owned`、`state_locals_parameters`、`operand_reference`、`publish_loop_result`。Compiler 为 `rx_unification_commit`、`rx_walk_unification`、`constant_bindings`、`type_lookup`、`nominal_lookup`、`native_names`、`ir_function_columns`。移除随之变空的检查清单与测试构建接线。保留内部 RX/ZX 调用。Windows 路径解析继续使用 `resolvePathParts`，移除无调用方的原生导出 `resolvePathFrom`。

```mermaid
flowchart LR
    Request["编译或 CLI 请求"] --> RX["RX 编排与分支"]
    RX --> ZX["ZX 计算类型化行与状态"]
    ZX --> Store["RX 授权 Store 提交"]
    RX --> Host["宿主 I/O 与原生存储"]
    ZX --> Zig["生成 Zig"]
```

## 治理审计

| 指标                  |     CLI | Compiler |  Genz |  Core | Pkgs |     Std | Lint |    合计 |
| --------------------- | ------: | -------: | ----: | ----: | ---: | ------: | ---: | ------: |
| `mutable_opaque` 声明 |     0→0 |      0→0 |   3→2 |   0→0 |  0→0 |     0→0 |  0→0 |     3→2 |
| `opaque` 声明         |   35→29 |      3→3 |   0→0 | 16→15 |  0→0 |     0→0 |  0→0 |   54→47 |
| `.d.zx` 文件          |   26→26 |    17→16 | 24→23 | 14→14 |  0→0 |   23→23 |  0→0 | 104→102 |
| `.d.zx` 函数声明      | 277→269 |      8→7 | 84→68 | 86→83 |  0→0 | 190→190 |  0→0 | 645→617 |
| RX `host.*`           |     0→0 |      3→3 |   0→0 |   0→0 |  0→0 |     0→0 |  0→0 |     3→3 |
| `.store.rx` 文件      |   17→18 |    57→58 | 13→16 |   0→0 |  1→1 |     0→0 |  0→0 |   88→93 |
| 授权的 `void` ZX      |   22→23 |    50→51 | 23→28 |   0→0 |  1→1 |     0→0 |  0→0 |  96→103 |
| RX `<Loop>`           |   70→71 |    91→93 | 41→41 |   0→0 |  0→0 |     0→0 |  1→1 | 203→206 |
| 删除的 `.zig` 文件    |       7 |      151 |     7 |    21 |    1 |       0 |    2 |     189 |

业务 `.d.zx` 函数声明 **455→427**，非 CLI Store **71→75**。与 Wave 115 同口径的六包 RX 循环为 **202→205**。受保护的 `uniqueness/atomic/` 和 `partition/` 与基线相同，Genz 保留的 8 处原子读取逐位置一致。内存写、列写、业务非 setter `void` ZX、标准库越界、手动 Arena、RX `memory.*`、`zig:*` 导入与 `U32Buffer` 均为 **0→0**。

Zig 文件数按物理删除计，包含适配器合并。验收的职责迁移以正式调用路径为准。

## 三阶段自编译与生成比对

Wave 115 Stage 2 的 SHA-256 为 `508d6cf0bbafcf8b429dba1e85f936c5b9e63dbdebb757c2d387724c7de3bd33`。Wave 116 的三个阶段均使用 ReleaseSmall 和四分区，各通过 **30/30** 步，三个二进制的 SHA-256 均为 `22f97b57b599a8fdb174cf5e8dbe8a6bceb6e0bad7a991ed8706a9af2c75fe97`。Stage 2 和 Stage 3 的 `cmp` 通过。

| 阶段                 | 墙钟（秒） | 峰值 RSS（字节） |
| -------------------- | ---------: | ---------------: |
| Stage 1 构建         |      41.53 |    2,115,846,144 |
| Stage 1 单清单冷探活 |       4.97 |    1,690,320,896 |
| Stage 2 构建         |      44.81 |    2,253,062,144 |
| Stage 3 构建         |      44.30 |    2,246,983,680 |

Stage 1 的 `main` 探活在 30 秒时限内完成，随后启动 Stage 2。构建 RSS 包含 Zig 后端编译进程，冷生成对照见下一节。

```mermaid
flowchart LR
    W115["Wave 115 Stage 2"] --> S1["Wave 116 Stage 1"]
    S1 --> Smoke["30 秒 main 探活"] --> S2["Stage 2"]
    S2 --> S3["Stage 3"]
    S1 --> Files["按路径与 SHA-256 核对生成文件"]
    S2 --> Files
    S2 --> Binary["逐字节核对引导器"]
    S3 --> Binary
```

Stage 1 和 Stage 2 的 `main` 逐一核对 **10,755/10,755** 个 Zig 文件。其余七份清单和标准 ABI 核对 **3,841/3,841** 个文件。合计 **14,596/14,596 PARITY_EXACT**，排除 `.zxc-inputs`。两代 Stage 2 在同一份 Wave 116 `main` 清单上也生成了相同的 **10,755** 个 Zig 文件。

## 冷基准

Darwin arm64，Zig 0.17.1。两代 ReleaseSmall Stage 2 使用同一份四分区清单和空的会话输出、缓存目录，六次生成均无复用。清单 SHA-256 为 `363554626b7a4490349af571e5d2666a107a26992b82abe581eb679293e1e532`。CPU 按每次采样的 user 与 sys 之和计算。

|   轮次 | 先运行   | Wave 115 墙钟 / user / sys / CPU（秒） | Wave 116 墙钟 / user / sys / CPU（秒） |   Wave 115 / 116 峰值 RSS（字节） |
| -----: | -------- | -------------------------------------: | -------------------------------------: | --------------------------------: |
|      1 | Wave 115 |            4.35 / 12.90 / 2.75 / 15.65 |            4.37 / 12.82 / 2.80 / 15.62 |     1,607,286,784 / 1,685,422,080 |
|      2 | Wave 116 |            4.34 / 12.87 / 2.69 / 15.56 |            4.26 / 12.79 / 2.64 / 15.43 |     1,606,647,808 / 1,689,370,624 |
|      3 | Wave 115 |            4.36 / 12.86 / 2.74 / 15.60 |            4.36 / 12.87 / 2.79 / 15.66 |     1,601,470,464 / 1,669,447,680 |
| 中位数 |          |        **4.35 / 12.87 / 2.74 / 15.60** |        **4.36 / 12.82 / 2.79 / 15.62** | **1,606,647,808 / 1,685,422,080** |

同清单中位数墙钟变化 **+0.01 秒**，CPU 变化 **+0.02 秒**，RSS 变化 **+78,774,272 字节（+75.12 MiB，+4.90%）**。Wave 116 的最大采样为 **1,689,370,624 字节**，与 Wave 115 历史参考值 **1,706,606,592 字节** 相差 **-17,235,968 字节**。相对 Wave 115 留档值，墙钟和 CPU 分别变化 **+0.02 秒**和 **+0.04 秒**。相对 Wave 80 固定基线，墙钟和 CPU 分别变化 **+1.35 秒**和 **+1.03 秒**。两项时间均在门限内。 [Wave 80 固定基线](wave-076-080.md)

## 静态检查与串行验证

`git diff --check` 通过。最终源码中 `zig ast-check` 通过 **288/288**。对每个变更的 RX/ZX 文件执行格式化，重新构建的 ReleaseSmall CLI 对同一批文件逐个运行 `zxc fmt --check` 和 `zxc lint`，各通过 **324/324**。

| 顺序 | 目录                | 命令                                                                                | 结果                                            |
| ---: | ------------------- | ----------------------------------------------------------------------------------- | ----------------------------------------------- |
|    1 | `packages/core`     | `zig build -Doptimize=ReleaseSafe`                                                  | 1/1 步                                          |
|    2 | `packages/genz`     | `zig build -Doptimize=ReleaseSafe`                                                  | 5/5 步                                          |
|    3 | `packages/lint`     | `zig build -Doptimize=ReleaseSafe -Dseed=true`                                      | 5/5 步                                          |
|    4 | `packages/compiler` | `zig build -Doptimize=ReleaseSafe -Dstage0=""`                                      | 42/42 步                                        |
|    5 | `packages/compiler` | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 34/34 步，372/372 项                            |
|    6 | `packages/pkgs`     | `zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"`      | 7/7 步                                          |
|    7 | `packages/cli`      | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 105/105 步，34/34 项，运行时 30/30，Store 4/4   |
|    8 | `packages/cli`      | `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0="$STAGE2"`     | 76/76 步                                        |
|    9 | `packages/test`     | `zig build test-verification -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`             | 72/72 步，公开 8/8、枚举 74/74、CLI 20/20       |
|   10 | `packages/test`     | `zig build test-backend-publish -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`          | 73/73 步，本次 6/6 项，另两组复用已通过的 12 项 |

各命令串行执行。Core 的默认构建核对包配置；Genz、Lint 与 Pkgs 构建各自的库。CLI 及相关验证日志的泄漏报告数为 **0**。新的 `packages/cli/zig-out/bin/zxc` SHA-256 为 `f67093c5529ce5f8ccc48433d6630eb0df6a2fb5947e1b88a255a6196eb080c1`。

## 产物交接

初始 seed 的原生目录导入已放入生成分支，谓词复用初始 seed 已有的捕获名称实现。循环快照修复后重新执行了三阶段构建、生成比对和串行回归。

`.zig-cache/.cleanup-keep` 仅登记 `.zig-cache/verification-tmp/wave116/stage2/bin/zxc-bootstrap`。更新登记后移除 Wave 115 目录和 Wave 116 临时产物，并按仓库清理流程预览和执行缓存回收。清理脚本额外回收 **2.83 GiB**。清理后的引导器哈希、CLI 执行权限和进程状态均已复核，结果为 **NO_SERVE**。
