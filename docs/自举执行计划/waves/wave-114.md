# Wave 114 自举执行记录（已验收 · 2026-11-28）

> 返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                              |
| ------------- | ------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 集成六条迁移路径，清零 Core 列写入和非 Store 授权的 `void` ZX，验证编译器自举。                   |
| Data · 证据   | 基线 `79c84a1d0`、Wave 113 Stage 2、同一 `main` 清单、Wave 80 固定性能基线和六套串行回归。        |
| Edges · 边界  | RX 保留流程，ZX 计算值，Store 承载跨调用状态。Zig 宿主保留原生资源适配和 I/O。                    |
| Answer · 验收 | 通过五类治理审计、三阶段自编译、逐文件生成比对、交替冷基准和六套回归，固定 Stage 2 供下一波使用。 |

## 正向自举与集成

- Core 和 Compiler 的函数发布使用类型化的行值。RX 通过 Store 提交预留容量、待发布行及完成进度，宿主将提交的值写入已预留的 IR 列。移除 `memory/column_set.zig` 与不再使用的列集合原生操作。`column_set_operations.d.zx` 剩余的三个行类型归回 `column_sets.d.zx`，从构建注册表移除原分片。
- Genz 将任务发布、AST 字段和语句序列的参数改为类型化值。函数体流程由 RX 调用前置条件和事务阶段。移除已无独立调用者的 `lower_preconditions`、`store_pending_initial` 和 `store_fallthrough` 生成入口，保留函数体 RX 对相应流程的调用。
- Compiler 的生成请求由 RX/ZX 选择可复用分析和准备新输入。硬件端口、分区工作和符号验证分别交由 RX/ZX 生成所需的计划。移除 `backends/hardware/validate.zig` 和 `verification/query/output.zig`。
- Compiler 的历史正文核对由 RX 循环推进，解析结果经 Store 传回。RX 决定何时降低或拒绝 Loop，ZX 扫描两种解析表示的源码依赖。移除 `flow_compile/loop.zig`、`history/admission.zig` 和 `source_graph/zx_edges.zig`。混合图复用保留生成的 ZX 输入判定。
- CLI 保留源发现、模板装载、库 staging 和 watch 的 RX 流程。由 RX 调用标准 I/O，并在 Store 中登记模板文件。命令清单和暂存目录由 RX/ZX 处理。CLI 构建层绑定自身生成的 `mkdir`、`stat` ABI，复用现有的只读布局校验和标准库 I/O。观测入口直接接收 `io`。Pkgs 通过 RX/ZX 组装验证包锁所需的依赖图输入，移除 `lock/validate.zig`。

```mermaid
flowchart LR
    RX["RX 编排"] --> ZX["ZX 计算与计划"]
    ZX --> Store["Store 提交"]
    Store --> Host["Zig 宿主适配与 I/O"]
```

## 五类治理审计

基线与工作树使用同一源码范围，计入未跟踪源码，排除测试、示例和生成缓存。逐文件复核 RX 循环并检查调用者，200 个原有 `<Loop>` 保留，Compiler 历史正文准入新增 1 个。正向自举审计通过。

| 指标                 |     CLI | Compiler |    Genz |   Core | Pkgs |     Std |        合计 |
| -------------------- | ------: | -------: | ------: | -----: | ---: | ------: | ----------: |
| `mutable_opaque`     |     0→0 |      0→0 |     3→3 |    0→0 |  0→0 |     0→0 |     **3→3** |
| `opaque`             |   35→35 |      3→3 |     0→0 |  20→18 |  0→0 |     0→0 |   **58→56** |
| `.d.zx` 函数声明     | 300→289 |     10→8 | 120→109 | 105→89 |  0→0 | 190→190 | **725→685** |
| RX `fn="host.*"`     |     0→0 |      5→3 |     0→0 |    0→0 |  0→0 |     0→0 |     **5→3** |
| `.store.rx`          |   16→16 |    55→57 |   12→12 |    0→0 |  1→1 |     0→0 |   **84→86** |
| `void` ZX            |   20→21 |    47→50 |   21→21 |    5→0 |  1→1 |     0→0 |   **94→93** |
| 授权 `$store` setter |   20→21 |    47→50 |   21→21 |    0→0 |  1→1 |     0→0 |   **89→93** |
| 非 setter `void` ZX  |     0→0 |      0→0 |     0→0 |    5→0 |  0→0 |     0→0 |     **5→0** |
| `memory_writes`      |     0→0 |      0→0 |     0→0 |    0→0 |  0→0 |     0→0 |     **0→0** |
| `column_writes`      |     0→0 |      0→0 |     0→0 |    2→0 |  0→0 |     0→0 |     **2→0** |
| 原子调用             |     0→0 |      0→0 |     8→8 |    0→0 |  0→0 |     0→0 |     **8→8** |
| `U32Buffer`          |     0→0 |      0→0 |     0→0 |    0→0 |  0→0 |     0→0 |     **0→0** |

业务声明 **535→495**，非 CLI Store **68→70**。`packages/std` 的不透明句柄和原子并发接口为 0，标准库和 Genz 指定保护路径的 Git 差异为空。手动 Arena 操作、RX `memory.*`、`zig:*` 导入和 `storeAtomicCell` 均为 0。8 处存量原子读取保持不变。

## 三阶段自举与生成比对

引导起点为 Wave 113 Stage 2，SHA-256 为 `f42ac4a77d7f6212cf24fc80f0d8217c740f1404c6421cc5b9e174f2ecba8125`。三个 ReleaseSmall 四分区阶段均通过 **30/30** 步。Stage 1 在 Stage 2 启动前以 **4.74 秒**通过 30 秒限时的 `main` 冷探活，分析 **5,102** 个模块并生成 **5,046** 项，复用 0 项。

| 阶段    | SHA-256                                                            |
| ------- | ------------------------------------------------------------------ |
| Stage 1 | `f480c34f3a9aed8ae5500ad4ffa43b6dc28d10f1ce892403cd6eb86e2c0eb942` |
| Stage 2 | `f480c34f3a9aed8ae5500ad4ffa43b6dc28d10f1ce892403cd6eb86e2c0eb942` |
| Stage 3 | `f480c34f3a9aed8ae5500ad4ffa43b6dc28d10f1ce892403cd6eb86e2c0eb942` |

`cmp` 确认三个二进制逐字节一致。三轮冷测中，Stage 1 与 Stage 2 的 **10,890/10,890** 个 `main` Zig 文件按路径和 SHA-256 完全一致。Wave 113 与 Wave 114 Stage 2 对同一清单生成的文件也逐一一致。两项比对均排除 `.zxc-inputs`。

其余八份构建清单和 `standard_abi.zig` 的 **4,043/4,043** 个 Zig 文件也完全一致。共核对 **14,933** 个生成文件，结果均为 **PARITY_EXACT**。

## 冷基准

Darwin arm64，Zig 0.17.1。两版工具均为四分区 ReleaseSmall Stage 2。每次使用空的输出目录和缓存目录，六次均零复用。`/usr/bin/time -lp` 记录墙钟、用户时间、系统时间和峰值 RSS。`main` 清单 SHA-256 为 `1c6a0503d8ab2673f213b8e0b6507d1caddc6b28cf92d8f64ff5bd1480f08f37`。

| 轮次 | 先运行   | Wave 113 墙钟 / 用户 / 系统（秒） | Wave 114 墙钟 / 用户 / 系统（秒） | Wave 113 / 114 峰值 RSS（字节） |
| ---: | -------- | --------------------------------: | --------------------------------: | ------------------------------: |
|    1 | Wave 113 |               4.42 / 12.79 / 2.90 |               4.30 / 12.84 / 2.71 |   1,630,765,056 / 1,632,157,696 |
|    2 | Wave 114 |               4.35 / 12.74 / 2.80 |               4.37 / 12.82 / 2.80 |   1,635,581,952 / 1,635,975,168 |
|    3 | Wave 113 |               4.41 / 12.83 / 2.90 |               4.33 / 12.79 / 2.80 |   1,632,681,984 / 1,637,285,888 |

同次对照的中位数墙钟 **4.41→4.33 秒**，CPU **15.69→15.59 秒**，RSS **1,632,681,984→1,635,975,168 字节**（**+3.14 MiB / +0.20%**）。相对 Wave 113 留档值，墙钟 **-0.01 秒**，CPU **-0.01 秒**，RSS **+26.58 MiB**。相对 Wave 80 固定基线，墙钟 **+1.32 秒**，CPU **+1.00 秒**。时间均在门限内。 [Wave 80 固定基线](wave-076-080.md)

## 静态检查与六套串行验证

`git diff --check` 通过，`zig ast-check` 通过 **82/82**。最终 ReleaseSmall CLI 的 `zxc fmt --check` 与 `zxc lint` 逐文件各通过 **232/232**。

各套构建使用 `--summary all`。`$STAGE2` 指 Wave 114 Stage 2。

| 顺序 | 目录                | 命令                                                                                | 结果                                                     |
| ---: | ------------------- | ----------------------------------------------------------------------------------- | -------------------------------------------------------- |
|    1 | `packages/compiler` | `zig build -Doptimize=ReleaseSafe -Dstage0=""`                                      | 42/42 步                                                 |
|    2 | `packages/compiler` | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 34/34 步，372/372 测试                                   |
|    3 | `packages/pkgs`     | `zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"`      | 7/7 步                                                   |
|    4 | `packages/cli`      | `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"` | 105/105 步，运行时 30/30，Store 独立复跑 4/4，泄漏报告 0 |
|    5 | `packages/cli`      | `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0="$STAGE2"`     | 76/76 步                                                 |
|    6 | `packages/test`     | `zig build test-verification -Doptimize=ReleaseSafe -Dstage0="$STAGE2"`             | 72/72 步，公开 8/8、枚举 74/74、CLI 20/20                |

## 产物清理

```mermaid
flowchart LR
    Seed["Wave 113 Stage 2"] --> S1["Wave 114 Stage 1"]
    S1 --> Smoke["30 秒 main 冷探活"] --> S2["Stage 2"]
    S2 --> S3["Stage 3"]
    S1 --> Generated["Stage 1 / 2 生成文件比对"]
    S2 --> Generated
    S2 --> Binary["Stage 1 / 2 / 3 二进制比对"]
    S3 --> Binary
    Generated --> Verify["六套验证通过后固定 Stage 2"]
    Binary --> Verify
```

`.zig-cache/.cleanup-keep` 仅登记 `.zig-cache/verification-tmp/wave114/stage2/bin/zxc-bootstrap`。Wave 113 和 Wave 114 的临时目录及日志已清理。完成清理脚本预览和 `--apply` 后，重新核对 Stage 2 的 SHA-256 和执行权限。进程检查为 `NO_SERVE`。日期目录没有临时文件，工作区改动留给 Orchestrator 复核。
