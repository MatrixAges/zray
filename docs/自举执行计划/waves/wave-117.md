# Wave 117 自举执行记录（已验收 · 2026-11-28）

> 返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                                  |
| ------------- | --------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 集成 Wave 117 的并行迁移，注销无调用方的生成入口，交接通过验收的 Stage 2。                                            |
| Data · 证据   | 基线 `51e2e20f1`、Wave 116 Stage 2、同一份四分区 `main` 清单、Wave 80 固定性能基线及各包串行回归。                    |
| Edges · 边界  | RX 保留阶段顺序、分支和 Store 授权，ZX 计算类型化值，原生宿主处理资源和 ABI。受保护的分区与唯一性原子目录按基线核对。 |
| Answer · 验收 | 静态检查和五类治理审计通过，三阶段二进制收敛，生成文件逐一一致，冷生成和串行套件通过后更新引导器保留项。              |

## 集成

- 核对调用引用后注销八项生成入口。`regular_call_emit`、`value_call_emit`、`object_update_statements`、`rx_read_non_null`、`path_write`、`rx_gateway_write_routes`、`binding_path_layout`、`function_prefix`。保留正式编排仍引用的内部 RX/ZX 模块。
- Genz 在 ZX 中用 `u32` 符号编号查找借用名称，交给 RX 完成对象更新和 Store 提交。修正 SIMD 列表读取、任务工作器字段投影及迭代求值的借用参数，保留 RX 调用分派。
- Compiler 对齐路径解析、对象形状识别、历史检查点、初始化器登记、IR 验证及制品装配的生成接口。Core 按目标类型读取借用列，使指针对齐和 ABI 一致。初始 seed 修正解析器字段、类型收集器接收者和原生类型视图接线。
- CLI 将包收据验证放入非空分支，库链接先取得当前模块再收窄 Store 输入，YAML 映射读取类型化的标量。清单资源测试使用生产构建的 libyaml 声明。
- 将分区适配器恢复到基线路径。保留 CLI ABI 文件编排和三处 RX 调用方共用的观察注册流程，恢复相应的三个基线宿主声明。CLI 声明实际为 **269→260**。

```mermaid
flowchart LR
    Request["编译或 CLI 请求"] --> RX["RX 分派、依赖和顺序"]
    RX --> ZX["ZX 计算类型化值"]
    ZX --> Result["计算结果"]
    Result --> Store["RX 显式授权 Store 提交"]
    RX --> Native["借用列、资源与平台 I/O"]
    ZX --> Output["生成 Zig 或返回验证结果"]
```

## 治理审计

| 指标                  |     CLI | Compiler |  Genz |  Core | Pkgs |     Std | Lint |    合计 |
| --------------------- | ------: | -------: | ----: | ----: | ---: | ------: | ---: | ------: |
| `mutable_opaque` 声明 |     0→0 |      0→0 |   2→2 |   0→0 |  0→0 |     0→0 |  0→0 |     2→2 |
| `opaque` 声明         |   29→27 |      3→3 |   0→0 | 15→13 |  0→0 |     0→0 |  0→0 |   47→43 |
| `.d.zx` 文件          |   26→26 |    16→16 | 23→23 | 14→14 |  0→0 |   23→23 |  0→0 | 102→102 |
| `.d.zx` 函数声明      | 269→260 |      7→7 | 68→57 | 83→83 |  0→0 | 190→190 |  0→0 | 617→597 |
| RX `host.*`           |     0→0 |      3→3 |   0→0 |   0→0 |  0→0 |     0→0 |  0→0 |     3→3 |
| `.store.rx` 文件      |   18→19 |    58→58 | 16→20 |   0→0 |  1→1 |     0→0 |  0→0 |   93→98 |
| 授权的 `void` ZX      |   23→24 |    51→51 | 28→32 |   0→0 |  1→1 |     0→0 |  0→0 | 103→108 |
| RX `<Loop>`           |   71→72 |    93→93 | 41→42 |   0→0 |  0→0 |     0→0 |  1→1 | 206→208 |
| 删除的 `.zig` 文件    |       5 |      124 |    44 |     3 |    2 |       0 |    2 |     180 |

业务 `.d.zx` 函数声明 **427→407**，非 CLI Store **75→79**，六包同口径 RX 循环 **205→207**。Genz 求值声明 **42→34**，AST 行声明 **26→23**。Zig 文件数包含适配器物理归并，实际职责迁移按正式调用路径核对。

`memory_writes`、`column_writes`、非 setter `void` ZX、标准库越界、手动 Arena、RX `memory.*`、`zig:*` 导入、`U32Buffer` 与 `storeAtomicCell` 均为 **0→0**。`uniqueness/atomic/` 和 `partition/` 与基线逐文件一致，Genz 的 8 处存量原子读取保留在原位置。

## 三阶段自编译与生成比对

Wave 116 Stage 2 的 SHA-256 为 `22f97b57b599a8fdb174cf5e8dbe8a6bceb6e0bad7a991ed8706a9af2c75fe97`。Wave 117 三阶段均以 `ReleaseSmall -Dgenerated-partitions=4` 通过 **30/30** 步。三个二进制的 SHA-256 均为 `54656b1b98e0e5ad144674bf8b082a4bfa986494277174279edc0415345e9ac9`，Stage 2 与 Stage 3 的 `cmp` 通过。初始 seed 兼容修复后的重建得到相同哈希。

| 阶段               | 首次通过墙钟（秒） | 首次峰值 RSS（字节） | 最终复核墙钟（秒） | 最终复核峰值 RSS（字节） |
| ------------------ | -----------------: | -------------------: | -----------------: | -----------------------: |
| Stage 1 构建       |              60.55 |        2,128,035,840 |              38.78 |            2,136,457,216 |
| Stage 1 单清单探活 |               4.97 |        1,629,306,880 |               5.59 |            1,623,506,944 |
| Stage 2 构建       |              65.65 |        2,474,622,976 |              39.17 |            2,119,188,480 |
| Stage 3 构建       |              66.37 |        2,469,445,632 |              39.25 |            2,124,742,656 |

两次 Stage 1 的冷探活均在 30 秒内完成，然后启动 Stage 2。构建 RSS 包含 Zig 后端进程。

```mermaid
flowchart LR
    Previous["Wave 116 Stage 2"] --> Stage1["Wave 117 Stage 1"]
    Stage1 --> Smoke["main 清单探活"] --> Stage2["Wave 117 Stage 2"] --> Stage3["Wave 117 Stage 3"]
    Stage1 --> Files["逐路径比对生成 Zig 和标准 ABI"]
    Stage2 --> Files
    Stage2 --> Binary["逐字节比对二进制"]
    Stage3 --> Binary
```

| 清单或产物       |                   逐文件一致数 |
| ---------------- | -----------------------------: |
| `main`           |                  10,753/10,753 |
| `collections`    |                          72/72 |
| `constant_seed`  |                          28/28 |
| `execution`      |                    3,316/3,316 |
| `growth`         |                        175/175 |
| `host`           |                        218/218 |
| `partition_seed` |                          14/14 |
| `snapshot_seed`  |                          15/15 |
| 标准 ABI         |                            1/1 |
| **合计**         | **14,592/14,592 PARITY_EXACT** |

逐路径与字节比对排除 `.zxc-inputs`。两代 Stage 2 的三轮同清单生成均逐一匹配 **10,753** 个 Zig 文件。最终探活与首次探活的生成文件也逐一一致。

## 冷基准

Darwin arm64，Zig 0.17.1。两代 ReleaseSmall Stage 2 使用相同的四分区清单，六次均从空输出和空生成缓存启动。清单 SHA-256 为 `6c128235103ccece86ae625665d16198dba4f752800de67b5f51020d00d2a652`。CPU 为每次采样的 user 与 sys 之和。

|   轮次 | 先运行   | Wave 116 墙钟 / user / sys / CPU（秒） | Wave 117 墙钟 / user / sys / CPU（秒） |   Wave 116 / 117 峰值 RSS（字节） |
| -----: | -------- | -------------------------------------: | -------------------------------------: | --------------------------------: |
|      1 | Wave 116 |            4.34 / 13.11 / 2.63 / 15.74 |            4.37 / 13.06 / 2.69 / 15.75 |     1,624,670,208 / 1,623,343,104 |
|      2 | Wave 117 |            4.41 / 13.12 / 2.74 / 15.86 |            4.36 / 13.07 / 2.75 / 15.82 |     1,624,014,848 / 1,627,750,400 |
|      3 | Wave 116 |            4.41 / 13.05 / 2.77 / 15.82 |            4.44 / 13.06 / 2.70 / 15.76 |     1,625,391,104 / 1,624,784,896 |
| 中位数 |          |        **4.41 / 13.11 / 2.74 / 15.82** |        **4.37 / 13.06 / 2.70 / 15.76** | **1,624,670,208 / 1,624,784,896** |

同清单中位数墙钟变化 **−0.04 秒**，CPU 变化 **−0.06 秒**，RSS 变化 **+114,688 字节**。Wave 117 的最高冷生成 RSS 为 **1,627,750,400 B**，比要求对照的 **1,685,422,080 B** 低 **57,671,680 B**。相对 Wave 80 固定基线，墙钟累计增加 **1.36 秒**，CPU 累计增加 **1.17 秒**，均在 3 秒门限内。 [Wave 80 固定基线](wave-076-080.md)

## 静态检查与串行验证

`git diff --check` 通过。`zig ast-check` 通过 **263/263**。逐文件执行 `zxc fmt --write` 后，用最终安装的 CLI 执行 `zxc fmt --check` 和 `zxc lint`，各通过 **267/267**。

| 顺序 | 目录                | 命令                                                                                  | 结果                                             |
| ---: | ------------------- | ------------------------------------------------------------------------------------- | ------------------------------------------------ |
|    1 | `packages/core`     | `zig build -Doptimize=ReleaseSafe`                                                    | 1/1 步                                           |
|    2 | `packages/genz`     | `zig build -Doptimize=ReleaseSafe`                                                    | 5/5 步                                           |
|    3 | `packages/lint`     | `zig build -Doptimize=ReleaseSafe -Dseed=true`                                        | 5/5 步                                           |
|    4 | `packages/compiler` | `zig build -Doptimize=ReleaseSafe -Dstage0=""`                                        | 42/42 步                                         |
|    5 | `packages/compiler` | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"`   | 34/34 步，372/372 项                             |
|    6 | `packages/pkgs`     | `zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"`        | 7/7 步                                           |
|    7 | `packages/cli`      | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"`   | 105/105 步，运行时 30/30，Store 4/4 单独复跑通过 |
|    8 | `packages/cli`      | `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0="$STAGE2"`       | 76/76 步，最终 CLI 已刷新                        |
|    9 | `packages/test`     | `zig build test-verification -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`               | 72/72 步，公开 8/8、枚举 74/74、CLI 20/20        |
|   10 | `packages/test`     | `zig build test-backend-publish -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`            | 73/73 步，18/18 项                               |
| 补验 | `packages/test`     | `zig build test-package-manifest-resources -Doptimize=ReleaseSafe -Dstage0="$STAGE2"` | 71/71 步，6/6 项                                 |

测试日志的泄漏报告数为 **0**。最终 `packages/cli/zig-out/bin/zxc` 可执行，`--help` 探活通过，SHA-256 为 `d923ddc126b5e156d1fa90d37fbed8ba996d8a3b0460f0a64cd0d9347084cd93`。

## 产物交接

`.zig-cache/.cleanup-keep` 仅登记 `.zig-cache/verification-tmp/wave117/stage2/bin/zxc-bootstrap`。更新登记后清除 Wave 116 和本轮临时核验产物，本轮目录保留 Stage 2。仓库清理脚本额外回收 **3.70 GiB**，可用空间为 **808.77 GiB**。清理后复核了引导器和 CLI 哈希、执行权限及 **NO_SERVE**。Git HEAD 为 `51e2e20f1`，集成变更留在工作区。
