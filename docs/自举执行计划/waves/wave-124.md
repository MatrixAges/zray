# Wave 124 自举执行记录（已验收 · 2026-11-29）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                                       |
| ------------- | -------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 串行集成返工后的 Compiler、Genz、Core、CLI 和 Pkgs 调用链，完成 Wave 124 验收。                                            |
| Data · 证据   | Git 基线 `055780d5f`、Wave 123 Stage 2、Wave 80 固定性能基线、三阶段生成产物及串行测试。                                   |
| Edges · 边界  | Genz 的 `uniqueness/atomic` 与 `partition` 受保护。禁止 Zig 文件合并，单文件净增上限 50 行，seed 净增上限 0 行。           |
| Answer · 验收 | 三阶段构建及 Stage 1 限时探活通过，Stage 2 和 Stage 3 产物一致，冷性能达标，根构建和十组串行验收通过。仅登记本波 Stage 2。 |

## 集成

- Compiler 依赖图的边收集进入 RX，`graph_selection` 使用 `validate.rx`。确认 `graph`、`graph_edges` 和 `rx_ast_reference_batch` 已无 Zig 调用方后，移除独立生成入口。表达式与程序的 retention 入口同时承担估算和保留，名称调整为 `expression_retention` 和 `program_retention`。
- ZX 分析消费解析器已经生成的索引语法。语法表的保留和复制进入 ZX，原生 AST 由兼容解析入口按契约提供。手写 analyzer 适配文件删 675 行，`parse.zig` 净删 101 行。
- Compiler、Genz、CLI 与 Pkgs 直接通过 Core 的 ZX 列视图读取字节、布尔值、无符号整数和借用列表。Core 声明从 Git 基线的 44 个降至 36 个，串行集成前为 43 个。CLI 的 Zig 锁文件迭代器调用现有的原生 `readListBool`。
- 集成中修复了 Genz 作用域字段表的编译期额度、轮次准备对已删除借用类型的引用，以及 CLI 的 `std:float` 和 `std:path.relative` ABI 转接。

```mermaid
flowchart LR
    Compiler[Compiler RX 编排与 ZX 分析] --> Views[Core ZX 列视图]
    Genz[Genz 唯一性分析与生成] --> Views
    CLI[CLI 清单与安装图] --> Views
    Pkgs[Pkgs 工作区与依赖] --> Views
    Views --> Rows[借用原有列和列表]
```

## 治理审计

以 `055780d5f` 对比工作区，含未跟踪源文件。

| 指标                              |                   基线 → Wave 124 |
| --------------------------------- | --------------------------------: |
| 业务 `.d.zx` 函数声明             |                           65 → 55 |
| CLI / Compiler / Genz / Core 声明 | 15 / 0 / 6 / 44 → 13 / 0 / 6 / 36 |
| `.d.zx` 文件（含 Std）            |                           85 → 85 |
| `.d.zx` 函数声明（含 Std）        |                         255 → 245 |
| `mutable_opaque`（Genz）          |                             2 → 2 |
| `opaque`（Core `AtomicRows`）     |                             1 → 1 |
| CLI `opaque`                      |                             0 → 0 |
| RX `host.*` 调用 / `U32Buffer`    |                     0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）         |            143（114）→ 143（113） |
| RX `<Loop>`                       |                         244 → 244 |
| 授权 setter / 其他 `void` ZX      |                 154 / 0 → 155 / 0 |
| `@ptrCast` / `anyopaque`          |               838 / 68 → 836 / 61 |

| 防合并门禁          | 实测                                                              |
| ------------------- | ----------------------------------------------------------------- |
| 总 Zig 净删行       | **1,489**（新增 622、删除 2,111，`TOTAL_ZIG_NET=-1489`）          |
| 单文件最大 Zig 净增 | **+19**，`packages/compiler/src/zx/frontend/parse_expression.zig` |
| seed Zig 净变       | **0**                                                             |
| 新增 Zig 文件       | **0**                                                             |
| 四类越界新增        | **0 / 0 / 0 / 0**                                                 |
| 受保护目录差异      | **0**                                                             |

**治理与防合并审计通过。** 四类门禁覆盖直接内存写入、原子和手动 Arena 操作及 RX 的 `memory.*` 调用，Std 可变句柄和原子接口，`zig:*` 导入，以及由外部状态副作用实现的 `void` ZX。唯一新增的 `void` ZX 由 CLI 库证明流程通过 RX Store setter 授权。既有 8 处原子单元格读取通过存量核对。

## 三阶段自编译

Darwin arm64，Zig 0.17.1，`ReleaseSmall`，四个生成分区，各阶段 29/29 步。Wave 123 Stage 2 的 SHA-256 为 `3e281b5d91eefb7a3d625a9b8035b83fad79ecacac13ef6a5c16f24584adbe66`。Stage 1 在 30 秒限时内生成 10,444 个 Zig 文件。

```mermaid
flowchart LR
    Source[同一份 Wave 124 构建清单] --> S1[Wave 123 Stage 2 构建 Stage 1]
    S1 --> Smoke[30 秒内生成 main]
    Smoke --> S2[Stage 1 构建 Stage 2]
    S2 --> S3[Stage 2 构建 Stage 3]
    S2 --> Compare[比较二进制与生成 Zig]
    S3 --> Compare
```

Stage 1、Stage 2 和 Stage 3 的 SHA-256 均为 `182084c2170f724a4e723eb65269e6f9ec02595f04a10be62871921f785dfe1f`。Stage 2 和 Stage 3 以独立空输出与函数缓存运行，各生成文件逐字节一致，**`PARITY_EXACT 14581`**。其中 `main` 10,444、`execution` 3,635、`collections` 72、`constant_seed` 28、`growth` 172、`host` 200、`partition_seed` 14、`snapshot_seed` 15、标准 ABI 1。

## 冷 `main` 基准

两版 Stage 2 使用同一份 Wave 124 四分区清单，三轮交错串行执行，每轮使用空输出与函数缓存。每对生成产物的 10,444 个 Zig 文件逐字节一致。

| 轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| ---: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|    1 | Wave 123 |       4.70 |          14.44 |           2.65 |        17.09 | 1,636,384,768 |
|    1 | Wave 124 |       4.81 |          14.85 |           2.73 |        17.58 | 1,627,619,328 |
|    2 | Wave 124 |       4.78 |          14.85 |           2.73 |        17.58 | 1,624,014,848 |
|    2 | Wave 123 |       4.63 |          14.47 |           2.59 |        17.06 | 1,642,217,472 |
|    3 | Wave 123 |       4.65 |          14.47 |           2.69 |        17.16 | 1,633,763,328 |
|    3 | Wave 124 |       4.70 |          14.85 |           2.61 |        17.46 | 1,623,916,544 |

| 对照              | 墙钟 / CPU 中位数（秒） | Wave 124 差值（秒） | 容差       |
| ----------------- | ----------------------: | ------------------: | ---------- |
| Wave 124          |        **4.78 / 17.58** |                   — | —          |
| Wave 123 同源对照 |            4.65 / 17.09 |       +0.13 / +0.49 | ≤ +1，通过 |
| Wave 123 历史记录 |            4.61 / 16.97 |       +0.17 / +0.61 | ≤ +1，通过 |
| Wave 80 固定基线  |            3.01 / 14.59 |       +1.77 / +2.99 | ≤ +3，通过 |

Wave 124 峰值 RSS 中位数较 Wave 123 同源对照减少 12,369,920 B。固定基线的 CPU 容差剩余 0.01 秒。

`uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain` 与 `uniqueness_memo_write` 的生成包装与分区调用均走 `callValue`。四个入口的输入、输出与执行签名均与 Wave 123 生成 ABI 一致。

## 静态检查与串行回归

`git diff --check` 通过，改动与新增 Zig 文件的 `zig ast-check` 通过 41/41 个。Wave 124 ReleaseSmall CLI 对改动与新增的 RX/ZX 文件逐一执行 `fmt --check` 和 `lint`，各 254/254 个通过。

|   顺序 | 范围                                         | 结果                                          |
| -----: | -------------------------------------------- | --------------------------------------------- |
| 根构建 | `zig build`                                  | 86/86 步                                      |
|      1 | Core ReleaseSafe                             | 1/1 步                                        |
|      2 | Genz ReleaseSafe                             | 5/5 步                                        |
|      3 | Lint ReleaseSafe，`-Dseed=true`              | 5/5 步                                        |
|      4 | Compiler ReleaseSafe，空 `stage0`            | 41/41 步                                      |
|      5 | Compiler 测试，ReleaseSafe，Stage 2，四分区  | 33/33 步，372/372 项                          |
|      6 | Pkgs ReleaseSafe，Stage 2，四分区            | 7/7 步                                        |
|      7 | CLI 测试，ReleaseSafe，Stage 2，四分区       | 104/104 步，34/34 项                          |
|      8 | CLI ReleaseSmall，Stage 2，四分区            | 75/75 步                                      |
|      9 | `test-verification`，ReleaseSafe，Stage 2    | 72/72 步，公开入口 8/8、枚举 74/74、CLI 20/20 |
|     10 | `test-backend-publish`，ReleaseSafe，Stage 2 | 73/73 步，18/18 项                            |

全程 `ZXC_RESIDENT_GENERATOR=0`，验收日志报告 0 个泄漏，进程检查 `NO_SERVE`。

## 产物与交接

全部验收通过后，移除 Wave 123、两处 Wave 124 返工临时目录和本轮 69 个临时路径。清理登记只保留 `.zig-cache/verification-tmp/wave124/stage2/bin/zxc-bootstrap`，复核哈希与三阶段记录一致。改动留在工作区，交主控复核、提交与推送。
