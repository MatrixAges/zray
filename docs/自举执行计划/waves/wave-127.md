# Wave 127 自举执行记录（已验收 · 2026-11-29）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                                                                                                         |
| ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 验收 CLI、Compiler 和 Genz 的正向自举，核对生成产物和冷生成性能。                                                                                                                            |
| Data · 证据   | Git 基线 `860dc7c99`、Wave 126 Stage 2、Wave 80 固定性能基线、三阶段产物、三轮冷基准及串行验证日志。                                                                                         |
| Edges · 边界  | 保留 `flow.zig` 的 `buildLayers()`，保护 Genz 的 `analysis/uniqueness/atomic`、`analysis/partition` 和 `zx/lower.zig`。Zig 单文件净增上限 50 行，seed 净增上限 0 行，新增／删除比上限 0.25。 |
| Answer · 验收 | 三阶段构建通过，Stage 2 与 Stage 3 的引导器和生成代码一致，三轮冷生成逐文件一致且 CPU 中位数低于 17.59 秒。根构建与六套验证通过后，仅保留 Wave 127 Stage 2。                                 |

## 集成

- Compiler 在 RX/ZX 中完成常规调用需求重扫、生成指纹、工件联结及类型导入投影。常规调用重扫由 `scan_sources.rx` 的顺序 `<Loop>` 直接累积需求，Zig 宿主接收已选定的生成工作。
- Genz 在 RX/ZX 中构造唯一性摘要行，访查和缓存路径直接返回发布结果。宿主借用生成的行视图。轮次准备和回放仍通过 RX/ZX 调用摘要重置与清理逻辑。
- CLI 的 RX 检查流程在 ZX 中读取调用引用和延迟签名来源，并用 RX 编排 lint 的加载、格式和诊断步骤。
- Stage 1 编译发现类型导入的生成列使用 `u32`，宿主需要 `TypeId`。在 ABI 边界借用同一列。根构建补齐 CLI 对 Core 引用列读取器的清单注册，并以只读指针传递两个借用列描述符。两项 CLI 修正位于 Compiler 自编译清单之外。

```mermaid
flowchart LR
    Sources[模块源码与签名] --> Scan[Compiler RX 顺序重扫]
    Scan --> Jobs[待重新生成的调用]
    Summaries[唯一性摘要和历史缓存] --> Visits[Genz RX/ZX 访查]
    Visits --> Publication[摘要行和缓存发布结果]
    References[CLI 调用引用和签名] --> Columns[ZX 借用列投影]
    Columns --> Diagnostics[RX 检查与诊断]
```

## 治理审计

以 `860dc7c99` 对比最终工作区，覆盖 CLI、Compiler、Genz、Core、Pkgs 和 Std 的非测试源码，并纳入未跟踪源码。

| 指标                                   |                   基线 → Wave 127 |
| -------------------------------------- | --------------------------------: |
| 业务 `.d.zx` 函数声明                  |                           55 → 55 |
| CLI / Compiler / Genz / Core 声明      | 13 / 0 / 6 / 36 → 13 / 0 / 6 / 36 |
| `.d.zx` 文件 / 声明（含 Std）          |               85 / 245 → 85 / 245 |
| `mutable_opaque` 类型（Genz）          |                             2 → 2 |
| `opaque` 类型（Core `AtomicRows`）     |                             1 → 1 |
| RX `host.*` 调用 / ZX `U32Buffer`      |                     0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）              |            144（114）→ 142（112） |
| RX `<Loop>`（六包 / 含 Lint）          |             247 / 248 → 248 / 249 |
| 授权 setter / 其他 `void` ZX           |                 157 / 0 → 155 / 0 |
| `@ptrCast` / `anyopaque`（含构建源码） |               833 / 59 → 823 / 59 |

`mutable_opaque` 字面出现次数为 3，Compiler 1、Genz 2。`opaque` 字面出现次数为 18，Compiler 1、Genz 14、Core 3。两项均与基线一致，其余受审计包为 0。Genz 保有 8 处原子单元读取。CLI 的 `rx/checking/host.d.zx` 净删 25 行。

| 防合并门禁          | 实测                                                             |
| ------------------- | ---------------------------------------------------------------- |
| 总 Zig 净删行       | **2,556**（新增 433、删除 2,989，`TOTAL_ZIG_NET=-2556`）         |
| 单文件最大 Zig 净增 | **0**                                                            |
| seed Zig 净变       | **−375**（`*seed.zig`）。另计前缀命名和类型辅助文件后为 **−697** |
| Zig 新增／删除比    | **0.14486450**，上限 0.25                                        |
| `@ptrCast` 净降     | **10**（Compiler 1、Genz 9）                                     |
| 新增 Zig 文件       | **0**                                                            |
| 四类越界新增        | **0 / 0 / 0 / 0**                                                |
| 受保护路径差异      | **0**                                                            |

CLI、Compiler、Genz、Core 的 Zig 净变分别为 −37、−2,077、−434 和 −8 行，Pkgs 和 Std 均为 0。跨文件核对中，连续五行删增匹配数为 0。`flow.zig` 的 `buildLayers()` 仍在正式调用链上。

复核 15 个失去 Zig 引用的生成入口。14 个在 RX/ZX 仍有调用或导入，只移除零调用者的 `uniqueness_summaries_lifecycle` 注册项，`entries.zig` 的入口从 640 降到 639。

## 三阶段自编译

Darwin arm64，Zig 0.17.1，`ReleaseSmall`，四个生成分区。三个阶段均通过 **29/29** 步。Stage 1 在 30 秒限时内生成 **10,528** 个 `main` Zig 文件，探活退出后启动 Stage 2。

| 引导器           | SHA-256                                                            |
| ---------------- | ------------------------------------------------------------------ |
| Wave 126 Stage 2 | `8b77e755e385753514030ed3e373f7fc0561788c4bddedba4ea36d5d32fcd08d` |
| Wave 127 Stage 1 | `0423817c96dfe1d6d547bc85e0505be3c024e74e52ccf0a348725b6bcb4c9772` |
| Wave 127 Stage 2 | `0423817c96dfe1d6d547bc85e0505be3c024e74e52ccf0a348725b6bcb4c9772` |
| Wave 127 Stage 3 | `0423817c96dfe1d6d547bc85e0505be3c024e74e52ccf0a348725b6bcb4c9772` |

```mermaid
flowchart LR
    Previous[Wave 126 Stage 2] --> S1[Wave 127 Stage 1]
    S1 --> Smoke[30 秒限时生成 main]
    Smoke --> S2[Wave 127 Stage 2]
    S2 --> S3[Wave 127 Stage 3]
    S2 --> Compare[二进制哈希与生成文件逐字节核对]
    S3 --> Compare
```

Stage 2 与 Stage 3 的 **14,681** 个生成 Zig 文件逐字节一致。各清单使用独立空输出和函数缓存，含 `main` 10,528、`execution` 3,651、`collections` 72、`constant_seed` 28、`growth` 172、`host` 200、`partition_seed` 14、`snapshot_seed` 15，以及标准 ABI 1 个。

## 冷 `main` 基准

Wave 126 与 Wave 127 Stage 2 使用同一份 Wave 127 四分区清单，独占交错执行三轮。每次运行前清空生成输出和函数缓存。总 CPU 中位数按各轮用户和系统 CPU 之和计算。

| 轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| ---: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|    1 | Wave 126 |       4.64 |          14.46 |           2.73 |        17.19 | 1,670,938,624 |
|    1 | Wave 127 |       4.64 |          14.52 |           2.71 |        17.23 | 1,668,546,560 |
|    2 | Wave 127 |       4.75 |          14.56 |           2.78 |        17.34 | 1,668,268,032 |
|    2 | Wave 126 |       4.67 |          14.47 |           2.73 |        17.20 | 1,672,642,560 |
|    3 | Wave 126 |       4.64 |          14.43 |           2.75 |        17.18 | 1,672,429,568 |
|    3 | Wave 127 |       4.71 |          14.59 |           2.80 |        17.39 | 1,670,332,416 |

| 对照              | 墙钟 / CPU 中位数（秒） | Wave 127 差值（秒） | 容差       |
| ----------------- | ----------------------: | ------------------: | ---------- |
| Wave 127          |        **4.71 / 17.34** |                   — | —          |
| Wave 126 同源对照 |            4.64 / 17.19 |       +0.07 / +0.15 | ≤ +1，通过 |
| Wave 126 历史记录 |            4.67 / 17.23 |       +0.04 / +0.11 | ≤ +1，通过 |
| Wave 80 固定基线  |            3.01 / 14.59 |       +1.70 / +2.75 | ≤ +3，通过 |

常规调用重扫迁入顺序 RX 循环后，整份冷 `main` 的总 CPU 中位数距 17.59 秒上限仍有 **0.25 秒**。峰值 RSS 中位数比同源 Wave 126 低 3,883,008 B。

两版每轮的 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain` 和 `uniqueness_memo_write` 均使用 `callValue`。排除 `.zxc-inputs` 后，三轮均为 **PARITY_EXACT**。每轮 **10,528** 个 Zig 文件的相对路径和内容完全一致，其中 `original/` 规范模块 **4,320** 个。

## 静态检查与串行回归

`git diff --check` 通过。初次 `zig ast-check` 通过 65 个文件，连同收口新增到变更范围的 2 个 Zig 文件，最终覆盖 **67/67**。工作区 CLI 和新编 CLI 的逐文件 `zxc fmt --check`、`zxc lint` 各通过 **77/77**。

|   顺序 | 范围                                                | 结果                                          |
| -----: | --------------------------------------------------- | --------------------------------------------- |
| 根构建 | `zig build`                                         | 86/86 步                                      |
|      1 | Compiler ReleaseSafe，空 `stage0`                   | 41/41 步                                      |
|      2 | Compiler 测试，ReleaseSafe，Stage 2，四分区         | 33/33 步，372/372 项                          |
|      3 | Pkgs ReleaseSafe，Stage 2，四分区                   | 7/7 步                                        |
|      4 | CLI 测试，ReleaseSafe，Stage 2，四分区              | 104/104 步，34/34 项，0 泄漏                  |
|      5 | CLI ReleaseSmall，Stage 2，四分区                   | 75/75 步，格式和 lint 各 77/77                |
|      6 | `test-verification`，ReleaseSafe，Stage 2，默认分区 | 72/72 步，公开入口 8/8、枚举 74/74、CLI 20/20 |

静态检查后的 Stage 1 和根构建分别发现了生成列类型与 CLI 清单、指针契约的问题，修复后重跑对应验收链。全程设置 `ZXC_RESIDENT_GENERATOR=0`，验收结束确认 `NO_SERVE`。

## 产物与交接

全部验证通过后复核 Wave 126 引导器哈希，清理 Wave 126、`wave127-w4` 和 Wave 127 临时产物。保留清单仅登记 `.zig-cache/verification-tmp/wave127/stage2/bin/zxc-bootstrap`。清理后再次核对 SHA-256 并确认 `NO_SERVE`。命令日志和三轮逐文件对照记录位于 `/tmp/codex-executor-runs/20261129-115145-80390/verification`。
