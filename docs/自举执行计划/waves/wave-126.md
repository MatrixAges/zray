# Wave 126 自举执行记录（已验收 · 2026-11-29）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                                                                                                        |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 验收 Compiler、Genz 和 CLI 的正向自举，核对实际退出的 Zig 实现与产物一致性。                                                                                                                |
| Data · 证据   | Git 基线 `92888b6b6`、Wave 125 Stage 2、Wave 80 固定性能基线、三阶段产物、三轮冷基准和串行测试日志。                                                                                        |
| Edges · 边界  | Genz 的 `analysis/uniqueness/atomic`、`analysis/partition`、`zx/lower.zig` 保持原样，`flow.zig` 保留 `buildLayers()`。Zig 单文件净增上限 50 行，seed 净增上限 0 行，新增／删除比上限 0.25。 |
| Answer · 验收 | Stage 2 和 Stage 3 的二进制与生成代码一致，冷 CPU 中位数低于 17.59 秒，根构建与六套验收通过后仅保留本波 Stage 2。                                                                           |

## 集成

- Compiler 的 RX/ZX 接管捕获参数的列构造、依赖扫描和签名批次发布，通过 `<Store>` 提交签名表行。工件构造、联结和语义缓存恢复沿用生成入口，移除六个旧 Zig 实现文件。首次引导仍由精简后的 seed 路径提供。
- Genz 在 RX/ZX 中完成唯一性缓存的批量定位和容量规划，以及数据流初始行的构造。Zig 宿主借用缓存索引和生成的列描述符，把规划结果写入既有表。
- CLI 在 RX/ZX 中编排库清单的渲染、文件写入和退役检查，准备工作区 lint 任务，并投影环境变量行。文件系统调用和生成 ABI 接线保留在宿主边界。
- 收口修正了验证查询和退役清单的可空值分支。缓存读取直接使用既有 ABI 描述符。CLI 清单通过输入接收既有文件名常量并直接引用 `Include` 的定义模块。保留原有库路径环境设置，另设 ZX 入口投影环境变量行。工作区 lint 复用 `fromText`，使清单判断接收其声明的 `u8[]` 输入。

```mermaid
flowchart LR
    Sources[源码与依赖] --> Compiler[Compiler RX 分析与发布]
    Compiler --> Signatures[签名表 Store]
    Cache[唯一性缓存记录与索引] --> Genz[Genz RX 批量规划]
    Genz --> Slots[缓存位置与容量]
    Library[库构建结果] --> Publication[CLI RX 发布]
    Publication --> Inventory[清单与退役计划]
```

## 治理审计

以 `92888b6b6` 对比最终工作区，覆盖 CLI、Compiler、Genz、Core、Pkgs 和 Std 的非测试源码，并纳入未跟踪文件。

| 指标                                   |                   基线 → Wave 126 |
| -------------------------------------- | --------------------------------: |
| 业务 `.d.zx` 函数声明                  |                           55 → 55 |
| CLI / Compiler / Genz / Core 声明      | 13 / 0 / 6 / 36 → 13 / 0 / 6 / 36 |
| `.d.zx` 文件 / 声明（含 Std）          |               85 / 245 → 85 / 245 |
| `mutable_opaque` 类型（均在 Genz）     |                             2 → 2 |
| `opaque` 类型（Core `AtomicRows`）     |                             1 → 1 |
| RX `host.*` 调用 / ZX `U32Buffer`      |                     0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）              |            144（114）→ 144（114） |
| RX `<Loop>`（六包 / 含 Lint）          |             247 / 248 → 247 / 248 |
| 授权 setter / 其他 `void` ZX           |                 157 / 0 → 157 / 0 |
| `@ptrCast` / `anyopaque`（含构建源码） |               855 / 59 → 833 / 59 |

| 防合并门禁          | 实测                                                             |
| ------------------- | ---------------------------------------------------------------- |
| 总 Zig 净删行       | **3,049**（新增 670、删除 3,719，`TOTAL_ZIG_NET=-3049`）         |
| 单文件最大 Zig 净增 | **0**                                                            |
| seed Zig 净变       | **−382**（`*seed.zig`）。另计前缀命名和类型辅助文件后为 **−602** |
| Zig 新增／删除比    | **0.18015596**，上限 0.25                                        |
| `@ptrCast` 净降     | **22**（CLI 1、Compiler 15、Genz 6）                             |
| 新增 Zig 文件       | **0**                                                            |
| 四类越界新增        | **0 / 0 / 0 / 0**                                                |
| 受保护路径差异      | **0**                                                            |

CLI、Compiler 和 Genz 的 Zig 净变分别为 −283、−2,663 和 −103 行，Core、Pkgs 和 Std 均为 0。CLI 库发布的 `host.d.zx` 删去 12 行过期类型定义。Genz 的 8 处原子单元读取均为存量。

逐项核对生成入口和调用路径。原 Zig 入口 `uniqueness_memo_reserve` 对应的 `reserve.rx` 已由缓存批处理 RX 直接调用，保留其声明。核对 Zig 差异及 RX/ZX 接管路径时，跨文件匹配的五行连续删除与新增代码为 0，`flow.zig` 的 `buildLayers()` 仍参与调用链。

## 三阶段自编译

Darwin arm64，Zig 0.17.1，`ReleaseSmall`，四个生成分区。三个阶段各通过 **29/29** 步。Stage 1 在 30 秒限时内生成 **10,517** 个 `main` Zig 文件，探活退出后启动 Stage 2。

| 引导器           | SHA-256                                                            |
| ---------------- | ------------------------------------------------------------------ |
| Wave 125 Stage 2 | `135d10f74231adac120d2e685324b2705d693d9709a2b9bc7f3572e537c80b07` |
| Wave 126 Stage 1 | `8b77e755e385753514030ed3e373f7fc0561788c4bddedba4ea36d5d32fcd08d` |
| Wave 126 Stage 2 | `8b77e755e385753514030ed3e373f7fc0561788c4bddedba4ea36d5d32fcd08d` |
| Wave 126 Stage 3 | `8b77e755e385753514030ed3e373f7fc0561788c4bddedba4ea36d5d32fcd08d` |

```mermaid
flowchart LR
    Previous[Wave 125 Stage 2] --> S1[Wave 126 Stage 1]
    S1 --> Smoke[30 秒限时生成 main]
    Smoke --> S2[Wave 126 Stage 2]
    S2 --> S3[Wave 126 Stage 3]
    S2 --> Compare[二进制哈希与生成文件逐字节核对]
    S3 --> Compare
```

Stage 2 与 Stage 3 的 **14,670** 个生成 Zig 文件逐字节一致。各清单使用独立空输出和函数缓存，含 `main` 10,517、`execution` 3,651、`collections` 72、`constant_seed` 28、`growth` 172、`host` 200、`partition_seed` 14、`snapshot_seed` 15，以及标准 ABI 1 个。

## 冷 `main` 基准

Wave 125 与 Wave 126 Stage 2 使用同一份 Wave 126 四分区清单，独占串行执行三轮。每次生成前清空输出和函数缓存。

| 轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| ---: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|    1 | Wave 125 |       4.75 |          14.82 |           2.79 |        17.61 | 1,675,755,520 |
|    1 | Wave 126 |       4.59 |          14.47 |           2.64 |        17.11 | 1,679,720,448 |
|    2 | Wave 126 |       4.67 |          14.53 |           2.70 |        17.23 | 1,677,787,136 |
|    2 | Wave 125 |       4.74 |          14.82 |           2.80 |        17.62 | 1,677,541,376 |
|    3 | Wave 125 |       4.73 |          14.83 |           2.81 |        17.64 | 1,681,670,144 |
|    3 | Wave 126 |       4.71 |          14.53 |           2.76 |        17.29 | 1,677,197,312 |

| 对照              | 墙钟 / CPU 中位数（秒） | Wave 126 差值（秒） | 容差       |
| ----------------- | ----------------------: | ------------------: | ---------- |
| Wave 126          |        **4.67 / 17.23** |                   — | —          |
| Wave 125 同源对照 |            4.74 / 17.62 |       −0.07 / −0.39 | ≤ +1，通过 |
| Wave 125 历史记录 |            4.69 / 17.47 |       −0.02 / −0.24 | ≤ +1，通过 |
| Wave 80 固定基线  |            3.01 / 14.59 |       +1.66 / +2.64 | ≤ +3，通过 |

总 CPU 以各轮用户和系统 CPU 之和取中位数，距 17.59 秒上限还余 **0.36 秒**。峰值 RSS 中位数较同轮 Wave 125 高 245,760 B。

两版每轮生成的四个唯一性入口 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain`、`uniqueness_memo_write` 均使用 `callValue`。三轮均为 **PARITY_EXACT**。排除 `.zxc-inputs` 后，每轮 **10,517** 个 Zig 文件的相对路径和内容完全一致，其中 `original/` 规范模块 **4,314** 个。

## 静态检查与串行回归

`git diff --check` 通过。初次 `zig ast-check` 通过 **44/44**，工作区 CLI 对迁移源码的 `zxc fmt --check` 和 `zxc lint` 各通过 **99/99**。收口中改动的文件再次检查。新 CLI 对最终变更的 RX/ZX 文件逐一检查，格式与 lint 各通过 **100/100**。

|   顺序 | 范围                                        | 结果                                          |
| -----: | ------------------------------------------- | --------------------------------------------- |
| 根构建 | `zig build`                                 | 86/86 步                                      |
|      1 | Compiler ReleaseSafe，空 `stage0`           | 41/41 步                                      |
|      2 | Compiler 测试，ReleaseSafe，Stage 2，四分区 | 33/33 步，372/372 项                          |
|      3 | Pkgs ReleaseSafe，Stage 2，四分区           | 7/7 步                                        |
|      4 | CLI 测试，ReleaseSafe，Stage 2，四分区      | 104/104 步，34/34 项，0 泄漏                  |
|      5 | CLI ReleaseSmall，Stage 2，四分区           | 75/75 步，格式和 lint 各 100/100              |
|      6 | `test-verification`，ReleaseSafe，Stage 2   | 72/72 步，公开入口 8/8、枚举 74/74、CLI 20/20 |

第六套按默认分区配置执行。CLI 集成修复的文件均在三阶段 Compiler 清单根之外。全程设置 `ZXC_RESIDENT_GENERATOR=0`，验收结束确认 `NO_SERVE`。

## 产物与交接

全部验收通过后复核 Wave 125 引导器哈希，并清理 Wave 125 与本波临时产物。保留清单仅登记 `.zig-cache/verification-tmp/wave126/stage2/bin/zxc-bootstrap`，清理后复核 SHA-256，并确认 `NO_SERVE`。原始日志和三轮逐文件对照结果位于 `/tmp/codex-executor-runs/20261129-104334-62300/verification`。源码和验收记录留在当前工作区。
