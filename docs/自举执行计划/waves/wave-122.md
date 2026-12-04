# Wave 122 自举执行记录（已验收 · 2026-11-29）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                            |
| ------------- | ----------------------------------------------------------------------------------------------- |
| Intent · 目标 | 串行集成本波迁移，验收引导器、冷生成性能和正式构建路径。                                        |
| Data · 证据   | Git 基线 `b29312c37`、Wave 121 Stage 2、四分区生成清单、Wave 80 固定基线和串行回归结果。        |
| Edges · 边界  | Watch 观察状态由 RX Store 承载，Zig 提供文件读取与 ABI 适配。两处受保护的 Genz 目录按基线核验。 |
| Answer · 验收 | 静态检查、四类越界审计、三阶段、冷基准、根构建和十组套件通过。验收后只登记本波 Stage 2。        |

## 集成

- 从仓库根目录检查生成模块导入、清单路径与 Zig 测试夹具。21 个候选名称均无调用，注销 22 条入口注册。`printer_module_range` 分别在 `main` 和 `host` 注册过，范围打印仍由 RX 选择流程调用。
- 发布夹具通过 CLI 的参数解析取得 `Options`。依赖解析接入观察 Store 和 `Inputs.context()`，通过 `contains()` 和 `paths()` 校验登记结果。
- 将宿主打印器所需的 `memory/columns` 接到现有原生内存模块。调用编排显式投影目标接收的字段，结果发布复用 ZX 的事务判定。
- 对齐资源列视图、缓存键字段和 AST 导入的生成 ABI。AST 导入按 `executeValue` 形状直接借用列描述和载荷。修正并行池方法的接收类型与 intake 的调用名称。

```mermaid
flowchart LR
    CLI[CLI 参数与依赖] --> Watch[RX 观察流程]
    Watch --> Registry[观察 Store]
    Watch --> IO[Zig 文件读取]
    Compiler[Compiler 生成请求] --> Workflow[RX 编排与 ZX 计算]
    Workflow --> State[操作 Store]
    Workflow --> Columns[借用的 IR 与 AST 列]
    Columns --> Printer[Genz 结构化输出]
```

## 静态检查与治理

用本波 ReleaseSmall CLI 逐文件执行 `zxc fmt --check` 与 `zxc lint`，两项各通过 353/353 个 RX/ZX 文件。`zig ast-check` 通过 153/153 个 Zig 文件，`git diff --check` 通过。

| 指标                     |   CLI | Compiler |    Genz |  Core |  Pkgs |     Std | Lint |    合计 |
| ------------------------ | ----: | -------: | ------: | ----: | ----: | ------: | ---: | ------: |
| 删除的 Zig 路径          |     8 |       16 |      38 |     0 |     0 |       0 |    0 |      62 |
| `.d.zx` 文件             | 24→24 |      9→7 |   23→23 | 13→13 |   0→0 |   23→23 |  0→0 |   92→90 |
| `.d.zx` 函数声明         | 28→17 |      2→2 |     8→7 | 60→59 |   0→0 | 190→190 |  0→0 | 288→275 |
| `opaque`                 |   2→0 |      0→0 |     0→0 |   4→3 |   0→0 |     0→0 |  0→0 |     6→3 |
| `mutable_opaque`         |   0→0 |      0→0 |     2→2 |   0→0 |   0→0 |     0→0 |  0→0 |     2→2 |
| `.store.rx`              | 28→29 |    67→74 |   29→31 |   0→0 |   1→1 |     0→0 |  0→0 | 125→135 |
| RX `<Loop>`              | 79→79 |  103→106 |   52→52 |   0→0 |   0→0 |     0→0 |  1→1 | 235→238 |
| RX `fn="host.*"`         |   0→0 |      0→0 |     0→0 |   0→0 |   0→0 |     0→0 |  0→0 |     0→0 |
| 授权 setter 的 `void` ZX | 35→37 |    56→63 |   44→46 |   0→0 |   1→1 |     0→0 |  0→0 | 136→147 |
| 非 setter 的 `void` ZX   |   0→0 |      0→0 |     0→0 |   0→0 |   0→0 |     0→0 |  0→0 |     0→0 |
| `U32Buffer`              |   0→0 |      0→0 |     0→0 |   0→0 |   0→0 |     0→0 |  0→0 |     0→0 |
| 非 seed Zig              | 67→59 |  232→216 |  135→97 | 41→41 |   2→2 |   87→87 |  2→2 | 566→504 |
| seed Zig                 |   0→0 |    84→84 | 133→133 |   0→0 |   0→0 |     0→0 |  0→0 | 217→217 |
| `@ptrCast`               | 98→85 |  453→449 | 257→253 | 54→52 | 42→42 |     3→3 |  0→0 | 907→884 |
| `anyopaque`              |   9→2 |      5→2 |   13→11 | 68→65 |   0→0 |     1→1 |  0→0 |   96→81 |

统计范围为各包的 `src` 与 `interfaces`。业务 `.d.zx` 函数声明 98→85，非 CLI Store 97→106。非 seed Zig 新增 0 个路径。

| 越界门禁                                            | 新增 |
| --------------------------------------------------- | ---: |
| 内存写入、原子与线程原语、手动 Arena、RX `memory.*` |    0 |
| `packages/std` 的 `mutable_opaque` 与原子接口       |    0 |
| 自举源码的 `zig:*` 导入                             |    0 |
| 未经 Store setter 授权的副作用 `void` ZX            |    0 |

Genz 的 8 处原子读取按同一口径登记。`packages/genz/src/analysis/uniqueness/atomic` 和 `packages/genz/src/analysis/partition` 的跟踪文件及未跟踪路径均无变动。

## 三阶段自编译

Darwin arm64，Zig 0.17.1，`ReleaseSmall`，四个生成分区。Stage 0 使用 Wave 121 Stage 2，SHA-256 为 `449997b74634d879b9960169b1f70e22c9ea4cdfb3c3353b3b7d0a1f82b4eaf5`。

```mermaid
flowchart LR
    Stage0[Wave 121 Stage 2] --> Stage1[Wave 122 Stage 1]
    Stage1 --> Smoke[30 秒限时 main 探活]
    Smoke --> Stage2[Wave 122 Stage 2]
    Stage2 --> Stage3[Wave 122 Stage 3]
    Stage2 --> Compare[二进制与生成文件逐字节比较]
    Stage3 --> Compare
```

Stage 1 探活生成 10,497 个 Zig 文件。三个阶段各通过 29/29 步，SHA-256 均为 `8c13ebedf97a4678ebdda4f8845671008c1a3070d120fb267e05338b22e01cc8`。

Stage 2 和 Stage 3 分别使用空输出目录与函数缓存，逐文件结果为 **`PARITY_EXACT 14587`**。其中 `main` 10,497、`execution` 3,594、`collections` 72、`constant_seed` 28、`growth` 172、`host` 194、`partition_seed` 14、`snapshot_seed` 15、标准 ABI 1。

## 冷 `main` 基准

两版 Stage 2 使用同一份 Wave 122 四分区清单和独立的空输出目录与函数缓存。三轮交错顺序为 121→122、122→121、121→122。每轮的 10,497 个生成 Zig 文件逐字节一致。

| 轮次 | 引导器   | 墙钟秒 | 用户 CPU 秒 | 系统 CPU 秒 | CPU 合计秒 | 峰值 RSS（B） |
| ---: | -------- | -----: | ----------: | ----------: | ---------: | ------------: |
|    1 | Wave 121 |   4.58 |       14.08 |        2.69 |      16.77 | 1,676,214,272 |
|    1 | Wave 122 |   4.58 |       14.22 |        2.73 |      16.95 | 1,653,522,432 |
|    2 | Wave 122 |   4.55 |       14.24 |        2.61 |      16.85 | 1,649,688,576 |
|    2 | Wave 121 |   4.57 |       14.04 |        2.71 |      16.75 | 1,671,102,464 |
|    3 | Wave 121 |   4.52 |       14.01 |        2.61 |      16.62 | 1,675,198,464 |
|    3 | Wave 122 |   4.57 |       14.25 |        2.65 |      16.90 | 1,645,821,952 |

| 中位数            | 墙钟秒 | CPU 秒 | 峰值 RSS（B） | Wave 122 墙钟 / CPU 差值 | 容差          |
| ----------------- | -----: | -----: | ------------: | -----------------------: | ------------- |
| Wave 122          |   4.57 |  16.90 | 1,649,688,576 |                        — | —             |
| Wave 121 同源对照 |   4.57 |  16.75 | 1,675,198,464 |      +0.00 秒 / +0.15 秒 | ≤ +1 秒，通过 |
| Wave 121 历史记录 |   4.55 |  16.70 | 1,550,221,312 |      +0.02 秒 / +0.20 秒 | ≤ +1 秒，通过 |
| Wave 80 固定基线  |   3.01 |  14.59 |             — |      +1.56 秒 / +2.31 秒 | ≤ +3 秒，通过 |

峰值 RSS 较同源对照减少 25,509,888 B，较 Wave 121 历史记录增加 99,467,264 B。四个入口 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain` 和 `uniqueness_memo_write` 的包装调用与分区实现均使用借用记录的 `callValue`。

首轮候选为 9.29 秒墙钟和 54.71 秒 CPU，主要增量来自系统时间。AST 导入在临时缓冲超出 2 KiB 栈空间时逐次映射和释放内存页。同清单的诊断运行中，`mmap` 从 Wave 121 的 13,322 次上升到 958,450 次。让这部分短期缓冲复用现有小块分配器后降到 18,506 次，诊断运行的生成阶段由约 7.0 秒回到约 2.5 秒。

## 串行构建与测试

|   顺序 | 范围                                           | 结果                                                 |
| -----: | ---------------------------------------------- | ---------------------------------------------------- |
| 根构建 | 默认 `zig build`                               | 86/86 步                                             |
|      1 | Core `ReleaseSafe`                             | 1/1 步                                               |
|      2 | Genz `ReleaseSafe`                             | 5/5 步                                               |
|      3 | Lint Seed `ReleaseSafe`                        | 5/5 步                                               |
|      4 | Compiler 空 `stage0`，`ReleaseSafe`            | 41/41 步                                             |
|      5 | Compiler 测试，`ReleaseSafe`，Stage 2          | 33/33 步，372/372 测试通过                           |
|      6 | Pkgs `ReleaseSafe`，Stage 2                    | 7/7 步                                               |
|      7 | CLI 测试，`ReleaseSafe`，Stage 2               | 104/104 步，34/34 测试通过，运行时 30 项、Store 4 项 |
|      8 | CLI `ReleaseSmall`，Stage 2                    | 75/75 步                                             |
|      9 | `test-verification`，`ReleaseSafe`，Stage 2    | 71/71 步，公开入口 8/8、枚举 74/74、CLI 20/20        |
|     10 | `test-backend-publish`，`ReleaseSafe`，Stage 2 | 72/72 步，18/18 测试通过                             |

全部日志均无分配泄漏报告。各阶段和套件都设置了 `ZXC_RESIDENT_GENERATOR=0`，进程检查结果为 `NO_SERVE`。

## 产物清理

所有检查通过后移除 Wave 121 核验目录与 Wave 122 的 87 个临时文件和目录。`.zig-cache/.cleanup-keep` 仅登记 Wave 122 的 `stage2/bin/zxc-bootstrap` 绝对路径。清理后 SHA-256 与三阶段记录一致，剩余约 779 GiB 可用空间。
