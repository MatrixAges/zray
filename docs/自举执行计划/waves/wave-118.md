# Wave 118 自举执行记录（已验收 · 2026-11-28）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                              |
| ------------- | ----------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 集成 Wave 118 跨包迁移，核对生成入口的调用关系，恢复类型化列的借用性能，完成引导器复现和串行回归。                |
| Data · 证据   | 基线 `bdb5a61a9`、Wave 117 Stage 2、同一份四分区 `main` 清单、Wave 80 固定性能基线及最终测试日志。                |
| Edges · 边界  | RX 保留分支、循环与 Store 授权。ZX 承担纯值计算。Zig 宿主承担借用、资源和平台 I/O。分区及唯一性原子目录沿用基线。 |
| Answer · 验收 | 静态检查、治理审计、三阶段二进制、生成文件、冷基准和串行套件均有独立结果。通过门限后交接 Stage 2。                |

## 集成

- 在 Zig、RX、ZX 和构建配置中核对 32 个候选。注销 31 个无调用方的独立生成入口，保留 `partition_cache_selection`，分区对象构建仍直接使用它。RX/ZX 内部依赖由现有编排继续引用。
- Genz 的普通表达式、并行任务和迭代变更由 RX 分派，ZX 计算列结果并通过既有宿主发布 AST。唯一性 memo 直接借用类型化列。Core 移除 `ListProjection` 句柄，Genz 复用 Core 已有的 `list_column/select` 读取。
- 按新的生成 ABI 对齐导出类型、输入借用和结果生存期。唯一性分析先读完决策再重置临时 arena。Gateway 只建立借用行指针表，两种归档解压继续由已注册的原生接口实现。
- 唯一性 memo 的四个序列化循环从可增长列表开始，复用已分配容量。修复前一次冷生成的 RSS 为 **4,772,298,752 B**，修复后的最终三轮见冷基准表。
- 注销的入口为 `lower_regular`、`lower_iteration`、`static_list_emit`、`rx_prepare_unification_frame`、`rx_plan_unification_frame`、`rx_merge_field_columns`、`input_records_read`、`gateway_route_services`、`library_publication_capacity`、`output_sections`、`equality_emit`、`switch_emit`、`input_frame_fingerprint`、`scan_input_directory`、`load_input_documents`、`input_interface_registration`、`input_output_fingerprint`、`input_records_write`、`run_symbolic_expression_call`、`lookup_symbolic_call`、`commit_pending_sources`、`iteration_assignment`、`partition_arguments_render`、`partition_object_paths`，以及 `partition_cache_` 下的 `prefix`、`external`、`external_order`、`members`、`schedule`、`complete`、`publish`。

```mermaid
flowchart LR
    Request[编译或 CLI 请求] --> RX[RX 编排分支与循环]
    RX --> ZX[ZX 计算类型化值]
    Native[宿主借用列与资源] --> RX
    ZX --> Result[结果与 AST 列]
    Result --> Store[RX 显式授权 Store 更新]
    Result --> Printer[统一 Zig 打印器]
```

## CPU 退化与修复

首轮隔离复测把退化定位到唯一性分析的五轮求解。函数分析 CPU 为 **5.964→10.045 秒**，五轮求解为 **5.611→9.555 秒**，其中首轮为 **4.086→6.804 秒**。同一组测量的生成作业 CPU 为 **3.612→3.658 秒**。

`ReadColumn` 和 `ListColumn` 变成显式记录后，原生参数判定仍只识别叶类型，导致 `intake` 等入口失去 `callValue`。生成 Zig 改用指针调用，在临时 arena 中反复构造中间描述符。通过同一清单的生成模块逐一核对，结构体分配位置如下。

| 入口                       | Wave 117 | 修复前 Wave 118 | 最终 Wave 118 |
| -------------------------- | -------: | --------------: | ------------: |
| `uniqueness_visit_intake`  |        4 |              57 |             5 |
| `uniqueness_memo_probe`    |        4 |              41 |             5 |
| `uniqueness_result_retain` |        3 |               5 |             3 |
| `uniqueness_memo_write`    |        0 |              34 |             0 |
| `uniqueness_flow_key`      |        0 |               0 |             0 |

在 Genz 的 ZX 判定和 Zig seed 中成对修复。原生调用的借用路径允许一层记录，逐字段使用原有叶类型规则。生成器可以传递借用描述符和中间值，正式结果保留既有 ABI。其他原生调用判定沿用原规则。

核对了 `flow`、`work`、`memo` 和 `program/visits` 的合并路径。`intake` 的两处 arena 重置条件和基线一致，指针结果读完后执行重置。性能修复只改了两份原生参数判定源码，完整保留合并、借用列和释放顺序。同清单冷跑 CPU 中位数从回归时的 **21.18 秒**降至 **16.35 秒**。

## 治理审计

| 指标                  |     CLI | Compiler |  Genz |  Core | Pkgs |     Std | Lint |    合计 |
| --------------------- | ------: | -------: | ----: | ----: | ---: | ------: | ---: | ------: |
| `mutable_opaque` 声明 |     0→0 |      0→0 |   2→2 |   0→0 |  0→0 |     0→0 |  0→0 |     2→2 |
| `opaque` 声明         |   27→27 |      3→3 |   0→0 | 13→10 |  0→0 |     0→0 |  0→0 |   43→40 |
| `.d.zx` 文件          |   26→24 |    16→16 | 23→23 | 14→14 |  0→0 |   23→23 |  0→0 | 102→100 |
| `.d.zx` 函数声明      | 260→252 |      7→7 | 57→44 | 83→81 |  0→0 | 190→190 |  0→0 | 597→574 |
| RX `host.*`           |     0→0 |      3→3 |   0→0 |   0→0 |  0→0 |     0→0 |  0→0 |     3→3 |
| `.store.rx` 文件      |   19→19 |    58→58 | 20→21 |   0→0 |  1→1 |     0→0 |  0→0 |   98→99 |
| 授权的 `void` ZX      |   24→24 |    51→51 | 32→33 |   0→0 |  1→1 |     0→0 |  0→0 | 108→109 |
| 非 setter `void` ZX   |     0→0 |      0→0 |   0→0 |   0→0 |  0→0 |     0→0 |  0→0 |     0→0 |
| RX `<Loop>`           |   72→73 |    93→93 | 42→42 |   0→0 |  0→0 |     0→0 |  1→1 | 208→209 |
| 删除的 `.zig` 文件    |       5 |       69 |    78 |    11 |    0 |       0 |    0 |     163 |

业务 `.d.zx` 声明 **407→384**，非 CLI Store **79→80**。Genz 表达式求值声明 **34→27**，AST 行声明 **23→17**，唯一性目录删除 **45** 份 Zig 文件。删除数包含 Zig 适配器的物理合并。职责的迁移按正式调用链与生成入口单独核验。

`memory_writes`、业务 `column_writes`、非 setter `void` ZX、标准库越界、手动 Arena、RX `memory.*`、`zig:*` 导入、`U32Buffer` 以及原子写均为 **0→0**。Genz `analysis/uniqueness/atomic/`、`analysis/partition/` 和 Compiler `backends/zig/partition/` 与基线逐文件一致。Genz 存量原子读取 **8→8**，Core 内部列所有权移交原语的调用 **8→8**。审计与前波同口径，排除测试夹具。

## 三阶段自编译与生成比对

Wave 117 Stage 2 的 SHA-256 为 `54656b1b98e0e5ad144674bf8b082a4bfa986494277174279edc0415345e9ac9`。由该引导器启动 Wave 118 三阶段，配置为 `ReleaseSmall -Dgenerated-partitions=4`，每阶段通过 **30/30** 步。

| 产物             | SHA-256                                                            |
| ---------------- | ------------------------------------------------------------------ |
| Stage 1          | `65375fde73b08ca302e751557f68cd4fe1cec821dff68933ed06e2e343c108e6` |
| Stage 2、Stage 3 | `250dbf98337e9446f1bbe15a44eeed075115235849b3c3d67d3beecee78deaa3` |

Stage 2 与 Stage 3 逐字节一致。Stage 1 由上一代编译器生成，Stage 2 开始使用新判定生成自身。

| 阶段               | 墙钟（秒） | user（秒） | sys（秒） | 峰值 RSS（字节） |
| ------------------ | ---------: | ---------: | --------: | ---------------: |
| Stage 1            |      65.70 |     124.29 |      7.88 |    2,275,688,448 |
| Stage 1 单清单探活 |       5.30 |      17.06 |      2.80 |    1,659,502,592 |
| Stage 2            |      66.71 |     128.27 |      7.88 |    2,295,382,016 |
| Stage 3            |      66.67 |     124.12 |      7.99 |    2,291,630,080 |

单清单探活在 30 秒内完成后启动 Stage 2。构建 RSS 含 Zig 后端进程。

```mermaid
flowchart LR
    Previous[Wave 117 Stage 2] --> Stage1[Wave 118 Stage 1]
    Stage1 --> Smoke[main 单清单探活] --> Stage2[Wave 118 Stage 2] --> Stage3[Wave 118 Stage 3]
    Stage1 --> Files[生成 Zig 与标准 ABI 逐文件比对]
    Stage2 --> Files
    Stage2 --> Binary[引导器逐字节比对]
    Stage3 --> Binary
```

| 清单或产物       |      Stage 1 与 Stage 2 一致数 |
| ---------------- | -----------------------------: |
| `main`           |                  10,692/10,692 |
| `collections`    |                          72/72 |
| `constant_seed`  |                          28/28 |
| `execution`      |                    3,281/3,281 |
| `growth`         |                        175/175 |
| `host`           |                        200/200 |
| `partition_seed` |                          14/14 |
| `snapshot_seed`  |                          15/15 |
| 标准 ABI         |                            1/1 |
| **合计**         | **14,478/14,478 PARITY_EXACT** |

按相对路径和文件内容核验生成 Zig，排除 `.zxc-inputs`。Wave 117 与 Wave 118 在同清单上的三次跨代比对结果相同，每次有 **9,102** 个文件一致、**1,482** 个文件内容变化、**88** 个旧路径移除、**108** 个新路径出现。差异包含值调用变体、ABI 布局和分区路径。每代引导器的三轮输出也分别逐字节一致，Wave 117 为 **10,672** 个文件，Wave 118 为 **10,692** 个文件。

## 冷基准

Darwin arm64，Zig 0.17.1。六次均从空输出和空生成缓存启动，使用同一份四分区 `main` 清单，SHA-256 为 `6cf4840e1943f8aec80360abf2f3c0a20025213ffbe8255b8c3f918597d406f0`。CPU 为每次运行的 user 与 sys 之和。

|   轮次 | 先运行   | Wave 117 墙钟 / user / sys / CPU（秒） | Wave 118 墙钟 / user / sys / CPU（秒） | Wave 117 / 118 峰值 RSS（字节） |
| -----: | -------- | -------------------------------------: | -------------------------------------: | ------------------------------: |
|      1 | Wave 117 |            4.53 / 14.52 / 2.72 / 17.24 |            4.56 / 13.65 / 2.74 / 16.39 |   1,596,735,488 / 1,549,336,576 |
|      2 | Wave 118 |            4.53 / 14.55 / 2.73 / 17.28 |            4.47 / 13.62 / 2.73 / 16.35 |   1,602,682,880 / 1,549,008,896 |
|      3 | Wave 117 |            4.53 / 14.60 / 2.75 / 17.35 |            4.45 / 13.66 / 2.62 / 16.28 |   1,602,502,656 / 1,549,025,280 |
| 中位数 |          |            4.53 / 14.55 / 2.73 / 17.28 |            4.47 / 13.65 / 2.73 / 16.35 |   1,602,502,656 / 1,549,025,280 |

同清单中位数墙钟 **-0.06 秒**，CPU **-0.93 秒**，RSS **-53,477,376 B**。相对 Wave 80 的固定基线 `3.01 秒墙钟 / 14.59 秒 CPU`，累计变化分别为 **+1.46 秒**和 **+1.76 秒**。单阶段与累计门限均通过。Wave 118 的最高冷生成 RSS 为 **1,549,336,576 B**，低于指定参考 **75,448,320 B**。 [Wave 80 固定基线](wave-076-080.md)

## 静态检查与串行回归

`git diff --check` 通过。`zig ast-check` 通过 **315/315**。用最终 CLI 逐文件执行 `zxc fmt --write`、`zxc fmt --check` 和 `zxc lint`，各通过 **256/256**。格式化复核没有修改源码。

| 顺序 | 目录                | 命令                                                                                | 结果                                      |
| ---: | ------------------- | ----------------------------------------------------------------------------------- | ----------------------------------------- |
|    1 | `packages/core`     | `zig build -Doptimize=ReleaseSafe`                                                  | 1/1 步                                    |
|    2 | `packages/genz`     | `zig build -Doptimize=ReleaseSafe`                                                  | 5/5 步                                    |
|    3 | `packages/lint`     | `zig build -Doptimize=ReleaseSafe -Dseed=true`                                      | 5/5 步                                    |
|    4 | `packages/compiler` | `zig build -Doptimize=ReleaseSafe -Dstage0=""`                                      | 42/42 步                                  |
|    5 | `packages/compiler` | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 34/34 步，372/372 项                      |
|    6 | `packages/pkgs`     | `zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"`      | 7/7 步                                    |
|    7 | `packages/cli`      | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 105/105 步，运行时 30/30，Store 4/4       |
|    8 | `packages/cli`      | `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0="$STAGE2"`     | 76/76 步，CLI 已重新安装                  |
|    9 | `packages/test`     | `zig build test-verification -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`             | 72/72 步，公开 8/8、枚举 74/74、CLI 20/20 |
|   10 | `packages/test`     | `zig build test-backend-publish -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`          | 73/73 步，18/18 项                        |

测试日志的泄漏报告数为 **0**。最终 `packages/cli/zig-out/bin/zxc` 可执行且 `--help` 通过，SHA-256 为 `23a50a4db1c6ce45cd961e6dc80eefdd7a8b3e29eba76ac1827d30155a431509`。

## 产物交接

性能、生成比对和十项串行套件通过后，`.zig-cache/.cleanup-keep` 更新为仅登记 `.zig-cache/verification-tmp/wave118/stage2/bin/zxc-bootstrap`。对照使用经 SHA-256 核验的原 Wave 117 引导器，复用现有产物完成核验。随后将 Wave 117 核验目录及 Wave 118 的 **62** 项临时产物移出工作区。仓库清理脚本释放 **2.07 GiB**，可用空间为 **798.40 GiB**。

清理后复核 Stage 2 与 CLI 哈希，CLI `--help` 探活通过，确认 **NO_SERVE**。Git HEAD 为 `bdb5a61a9`，集成变更留在工作区。
