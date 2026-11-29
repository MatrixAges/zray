# Wave 125 自举执行记录（已验收 · 2026-11-29）

返回 [总览](../README.md) · [越界台账](../越界写法治理清单.md)

| IDEA          | 内容                                                                                                            |
| ------------- | --------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 验收 Compiler、Genz、Core 和 CLI 的正向自举，以及唯一性分析的零拷贝修复。                                       |
| Data · 证据   | Git 基线 `9c348d523`、Wave 124 Stage 2、Wave 80 固定性能基线、生成产物、三轮冷基准和串行测试。                  |
| Edges · 边界  | Genz 的 `uniqueness/atomic` 与 `partition` 受保护。单文件 Zig 净增上限 50 行，seed 净增上限 0 行。              |
| Answer · 验收 | Stage 2 和 Stage 3 二进制及生成代码一致，冷 CPU 中位数低于 17.59 秒，根构建和六套验收通过后只保留本波 Stage 2。 |

## 集成

- Compiler 的 RX/ZX 接管项目遍历、依赖联结、来源摘要和语法缓存批处理。符号定义表与验证调用缓存由 RX `<Store>` 承载，ZX 计算表项和更新结果，RX 通过 setter 发布。编译器移除三个独立生成入口。
- CLI 库发布在 RX 中生成构建描述、读取旧清单以规划退役，并在 RX/ZX 中渲染和写入新清单。根构建暴露出 CLI 生成输入缺少 Genz 库构建模块及其依赖。收口补齐了源码清单和 Core 索引别名，并让 CLI 复用 Compiler 已合并的 `ast_rows` 接口。
- 根构建还暴露了两处生成 ABI 接缝。XML 适配器显式初始化可选输入和子节点、兄弟节点链接。验证器传入只读绑定切片，复用原有存储。
- Genz 将唯一性访问的共享事实留在 `Body` 中。ARM64 布局探针显示，热路径的 `Context` 从 **1,112 B 降至 64 B**，公开 ABI 为 48 B，`body` 字段为指向既有记录的 8 B 只读指针。站点查询只在缺少预计算槽位时构造。修复前诊断的冷 CPU 中位数为 28.42 秒，收口重新实测为 17.47 秒。

```mermaid
flowchart LR
    Inputs[项目及符号输入] --> Compiler[Compiler RX 分析与验证]
    Compiler --> Stores[符号定义表与调用缓存]
    Publication[CLI 发布 RX] --> Library[Genz 库生成与清单写入]
    Facts[共享 Body] --> Context[借用事实的 Context]
    Context --> Visit[Genz 唯一性访问]
```

## 治理审计

以 `9c348d523` 对比最终工作区，纳入未跟踪源文件。审计覆盖 CLI、Compiler、Genz、Core、Pkgs 和 Std。

| 指标                               |                   基线 → Wave 125 |
| ---------------------------------- | --------------------------------: |
| 业务 `.d.zx` 函数声明              |                           55 → 55 |
| CLI / Compiler / Genz / Core 声明  | 13 / 0 / 6 / 36 → 13 / 0 / 6 / 36 |
| `.d.zx` 文件 / 声明（含 Std）      |               85 / 245 → 85 / 245 |
| `mutable_opaque`（均在 Genz）      |                             2 → 2 |
| `opaque`（Core `AtomicRows`）      |                             1 → 1 |
| RX `host.*` 调用 / ZX `U32Buffer`  |                     0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）          |            143（113）→ 144（114） |
| RX `<Loop>`（六包 / 含 Lint 全仓） |             243 / 244 → 247 / 248 |
| 授权 setter / 其他 `void` ZX       |                 155 / 0 → 157 / 0 |
| `@ptrCast` / `anyopaque`           |               836 / 61 → 825 / 59 |

| 防合并门禁          | 实测                                                       |
| ------------------- | ---------------------------------------------------------- |
| 总 Zig 净删行       | **1,025**（新增 639、删除 1,664，`TOTAL_ZIG_NET=-1025`）   |
| 单文件最大 Zig 净增 | **+32**，`packages/cli/build/source.zig`，用于注册生成输入 |
| seed Zig 净变       | **0**                                                      |
| 新增 Zig 文件       | **0**                                                      |
| 四类越界新增        | **0 / 0 / 0 / 0**                                          |
| 受保护路径差异      | **0**，含 `lower.zig` 与 `genz/src/zx/uniqueness/flow.zig` |

CLI、Compiler、Genz 的 Zig 净变分别为 −57、−796、−172 行，Core、Pkgs、Std 均为 0。`@ptrCast` 净降 **11** 处，分别来自 CLI 2 处、Compiler 6 处、Genz 3 处。

集成前原始 `git diff --numstat` 的新增／删除比为 **589/1648 ≈ 0.357403**，包含既有 `!generated` seed 块的重新缩进。补齐生成输入和 ABI 接缝后，原始比例为 **639/1664 ≈ 0.384014**。按总览规则 1 和本轮授权，结合 RX/ZX 实际接管职责、Zig 净删和构建、正确性、性能硬门禁判定通过。

治理复核确认四类越界零新增。已有 8 处 Genz 原子单元格读取仍是存量。新增的验证状态写入均由 RX 显式授权。收口的 Zig 修改限于生成输入登记和 ABI 接线。

## 三阶段自编译

Darwin arm64，Zig 0.17.1，`ReleaseSmall`，四个生成分区，三阶段均通过 **29/29** 步。Stage 1 在 30 秒限时内生成 10,499 个 `main` Zig 文件。

| 引导器           | SHA-256                                                            |
| ---------------- | ------------------------------------------------------------------ |
| Wave 124 Stage 2 | `182084c2170f724a4e723eb65269e6f9ec02595f04a10be62871921f785dfe1f` |
| Wave 125 Stage 1 | `294307f24cf7e5974134fca4445460b1d9c571bd4f8d4fd09d11c918c5a26243` |
| Wave 125 Stage 2 | `135d10f74231adac120d2e685324b2705d693d9709a2b9bc7f3572e537c80b07` |
| Wave 125 Stage 3 | `135d10f74231adac120d2e685324b2705d693d9709a2b9bc7f3572e537c80b07` |

```mermaid
flowchart LR
    Previous[Wave 124 Stage 2] --> S1[Wave 125 Stage 1]
    S1 --> Smoke[30 秒限时生成 main]
    Smoke --> S2[Wave 125 Stage 2]
    S2 --> S3[Wave 125 Stage 3]
    S2 --> Compare[二进制哈希和生成代码逐字节核对]
    S3 --> Compare
```

Stage 2 与 Stage 3 使用独立空输出和空函数缓存，生成 Zig **逐字节一致，共 14,652 个文件**。其中 `main` 10,499、`execution` 3,651、`collections` 72、`constant_seed` 28、`growth` 172、`host` 200、`partition_seed` 14、`snapshot_seed` 15、标准 ABI 1。

## 冷 `main` 基准

两版 Stage 2 使用同一份 Wave 125 四分区清单。三轮交错串行执行，逐次清空输出和函数缓存。

| 轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| ---: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|    1 | Wave 124 |       4.79 |          14.86 |           2.81 |        17.67 | 1,650,425,856 |
|    1 | Wave 125 |       4.70 |          14.83 |           2.68 |        17.51 | 1,658,585,088 |
|    2 | Wave 125 |       4.69 |          14.80 |           2.67 |        17.47 | 1,653,456,896 |
|    2 | Wave 124 |       4.81 |          14.94 |           2.80 |        17.74 | 1,649,213,440 |
|    3 | Wave 124 |       4.76 |          14.91 |           2.74 |        17.65 | 1,648,410,624 |
|    3 | Wave 125 |       4.68 |          14.83 |           2.63 |        17.46 | 1,656,881,152 |

| 对照              | 墙钟 / CPU 中位数（秒） | Wave 125 差值（秒） | 容差       |
| ----------------- | ----------------------: | ------------------: | ---------- |
| Wave 125          |        **4.69 / 17.47** |                   — | —          |
| Wave 124 同源对照 |            4.79 / 17.67 |       −0.10 / −0.20 | ≤ +1，通过 |
| Wave 124 历史记录 |            4.78 / 17.58 |       −0.09 / −0.11 | ≤ +1，通过 |
| Wave 80 固定基线  |            3.01 / 14.59 |       +1.68 / +2.88 | ≤ +3，通过 |

总 CPU 中位数以逐轮用户与系统 CPU 之和计算，距 17.59 秒上限还余 0.12 秒。峰值 RSS 中位数较同轮 Wave 124 增加 7,667,712 B。

两版引导器的四个唯一性入口 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain`、`uniqueness_memo_write` 均使用 `callValue`。三轮均复现 **212 个同路径内容差异、47 个独有路径**，其中 Wave 124 独有 23 个、Wave 125 独有 24 个。两边 **4,308 个 `original/` 规范模块文件名完全一致**。

内容差异来自 4 个 Core 字节序折叠函数及其相关输出（18 个路径），标量内联条件放宽后的 188 处生成变化（174 个内联声明和 14 个根目录桩替换），以及 6 个分区索引文件。三轮差异清单的 SHA-256 均为 `05d8252ac171d42f4c547c8a32a69dfe8b27e0251a59b2f71ce8f9cb2fa3230a`。

## 静态检查与串行回归

`git diff --check` 通过，`zig ast-check` 通过 **33/33**。工作区 CLI 和新构建的 ReleaseSmall CLI 分别逐文件执行 `zxc fmt --check` 与 `zxc lint`，两轮各 **229/229**。

|   顺序 | 范围                                        | 结果                                          |
| -----: | ------------------------------------------- | --------------------------------------------- |
| 根构建 | `zig build`                                 | 86/86 步                                      |
|      1 | Compiler ReleaseSafe，空 `stage0`           | 41/41 步                                      |
|      2 | Compiler 测试，ReleaseSafe，Stage 2，四分区 | 33/33 步，372/372 项                          |
|      3 | Pkgs ReleaseSafe，Stage 2，四分区           | 7/7 步                                        |
|      4 | CLI 测试，ReleaseSafe，Stage 2，四分区      | 104/104 步，34/34 项，0 泄漏                  |
|      5 | CLI ReleaseSmall，Stage 2，四分区           | 75/75 步，格式和 lint 各 229/229              |
|      6 | `test-verification`，ReleaseSafe，Stage 2   | 72/72 步，公开入口 8/8、枚举 74/74、CLI 20/20 |

第六套使用默认分区配置。全程设置 `ZXC_RESIDENT_GENERATOR=0`，验收和清理后均确认 `NO_SERVE`。

## 产物与交接

根构建和六套验收全部通过后，清理 Wave 124、`wave125-w3` 和 Wave 125 内除 Stage 2 外的临时产物。保留清单仅登记 `.zig-cache/verification-tmp/wave125/stage2/bin/zxc-bootstrap`，二进制哈希复核一致。`/tmp/codex-executor-runs` 保留验证日志。变更留在当前工作区。
