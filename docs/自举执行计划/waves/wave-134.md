# Wave 134 自举收口（已验收）

| IDEA          | 本波验收                                                                                                                                                      |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 为含 Store 的内部入口生成带类型的 `State`，共享源码初始化器，降低错误来源收集的开销，收口 Compiler、Genz 和 CLI 的 RX/ZX 迁移。                               |
| Data · 证据   | Git 基线 `a0ed10bc3`、Wave 133 Stage 2、八份构建清单、三阶段产物、分区类型编译及交错冷基准和串行测试日志。                                                    |
| Edges · 边界  | 保持已有入口 ABI、源码类型和借用关系。生产 Zig 增删比不超过 0.25，单文件净增不超过 50 行，seed 净变不大于 0，受保护路径零差异。                               |
| Answer · 验收 | 根构建和三阶段重生成通过，Stage 2 与 Stage 3 二进制一致。两个分区配置的 `State` 可编译，冷 `main` 总 CPU 中位数低于 17.59 秒，六套回归与三个 Store 目标通过。 |

## 集成

- Compiler 按物理 Store 对象登记源码初值，复用解析时校验过的类型表与同批代码生成分析。Genz 生成各内部入口的 `State`、初始化方法和已有入口的导出，内部编排使用共享保留方式，以支持调用方借入的值。独立应用继续按自身所有权分析决定回收方式。
- Genz 的错误来源收集在 ZX 中用单一游标逐行访问函数表，将名称、未知错误标记和被调用函数写入三列缓冲。每个函数行的结果只追加一次，游标推进与汇集成本随函数行数线性增长。
- Genz 的循环、作用域、AST 块、表示转换和增长流程由 RX 调度，ZX 负责选取与更新。Compiler 将模块装载、链接、恢复、语义合并和 RX 流程的纯逻辑放入 RX/ZX。CLI 的 RX 分析诊断也已迁入 ZX。
- 集成时保留 seed 的列表 `reserve` 调用，补齐包注册、明确可空分支与循环参数，修正 CLI 空列和 Growth 两种句柄的接线。生成缓存指纹升为 `v93`，State 发布指纹升为 `v9`。

```mermaid
flowchart LR
    Store["源码 Store 对象与初值"] --> Types["RX 解析与类型检查"]
    Types --> Registry["按对象身份登记"]
    Registry --> Init["共享初始化器 Zig 文件"]
    Registry --> State["按入口生成带类型的 State"]
    State --> ABI["入口适配器与分区清单"]
    Init --> ABI
```

```mermaid
flowchart LR
    Functions["函数表与类型表"] --> Cursor["ZX 游标逐行访问"]
    Cursor --> Walk["收集当前函数的直接错误与调用"]
    Walk --> Columns["追加名称、未知标记与被调用函数"]
    Columns --> Effects["计算函数错误集合"]
```

## 静态与治理审计

`git diff --check` 通过。46 个 Zig 文件通过 `ast-check`，126 个 RX/ZX 文件逐一通过 `fmt --check` 与 `lint`。核查包含跟踪文件和未跟踪源码。

| 指标                                            |                   基线 → Wave 134 |
| ----------------------------------------------- | --------------------------------: |
| 生产 Zig 新增 / 删除 / 净变 / 增删比            | +281 / −1,126 / −845 / 0.24955595 |
| 单文件最大 Zig 净增 / seed 净变 / 新增 Zig 文件 |  +22（`library/root.zig`）/ 0 / 0 |
| CLI / Compiler / Genz 生产 Zig 净变             |                 −10 / −183 / −652 |
| `@ptrCast` / `anyopaque`                        |               754 / 59 → 744 / 59 |
| `mutable_opaque` / `opaque` 类型声明            |                     2 / 1 → 2 / 1 |
| 业务 `.d.zx` 声明 / 含 Std 声明                 |               51 / 241 → 51 / 241 |
| RX `host.*` / ZX `U32Buffer`                    |                     0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）                       |            136（106）→ 136（106） |
| `void` ZX（授权 setter / 纯校验 / 其他）        |         154 / 0 / 0 → 154 / 1 / 0 |
| Compiler 独立生成入口                           |                         578 → 566 |

业务声明按 CLI、Compiler、Genz、Core、Pkgs 分别为 9、0、6、36、0，Std 有 190 条，声明文件共 83 个。`@ptrCast` 在 Compiler 减少 3 处，在 Genz 减少 7 处。按词扫描的 `mutable_opaque` 仍为 3 处（Compiler 1、Genz 2），`opaque` 仍为 18 处（Compiler 1、Genz 14、Core 3）。

四类越界写法零新增，Genz 保留 8 处原子读取。新增 `void` ZX 只检查边界与容量。受保护路径为空差异，`buildLayers()` 及其调用仍在。跨 Zig 文件的连续五行删增核查无匹配。

移除 12 个失去调用方的独立生成入口，包括 `rx_task_capture_narrow`、`state_constants`、`loop_fields_ownership`、`scope_reuse_enabled`、`consumer_projection`、`consumer_independent`、`loop_fields_layout`、`loop_fields_projection`、`prepare_iteration_borrow`、`prepare_iteration_input`、`prepare_iteration_types` 和 `rebuild_loop_fields`。依赖仍可通过 RX/ZX 内部调用解析。

## 三阶段与 ABI

根 `zig build` 通过 86/86 步。ReleaseSmall 四分区 Stage 1、Stage 2、Stage 3 各通过 29/29 步。Stage 1 的限时 `main` 冒烟用时 5.03 秒，在 Stage 2 启动前生成了 10,565 个 Zig 文件。

| 引导器                             | SHA-256                                                            |
| ---------------------------------- | ------------------------------------------------------------------ |
| Wave 133 Stage 2                   | `b3fda7f5ccb8fef8654daf6276a6bc15f22adecdea074d4e9e407cc3b4a79bc6` |
| Wave 134 Stage 1、Stage 2、Stage 3 | `d87fc996371773c57cba9fea5fbcb85c1b2a8794cc74923e5e972136658f44e4` |

Stage 2 和 Stage 3 通过二进制 `cmp`。三个 Wave 134 引导器重生成八份清单和标准 ABI，共 15,102 个 Zig 文件逐字节相同。`.zxc-files` 和 `.zxc-inputs` 也逐份相同。生成清单的汇总 SHA-256 为 `b8c2a596bfb6cc8a1fa4f81a184a40a14cea4897eea887fc9e4e83f01e0585dc`。

Stage 2 在 0 和 4 分区下分别为 `uniqueness_flow_solve`、`uniqueness_program`、`rx_traverse_flow` 生成 `State`。三个入口分别引用 1、1、2 个源码初始化器。两种构建的 Zig 类型编译都通过，覆盖 `initialize`、`deinit`、Store 槽位与值的类型，以及 `execute`、`executeIn` 和既有导出。

## 冷 `main` 基准

两版 Stage 2 交错生成同一份四分区 `main` 清单，每轮清空输出和函数缓存。总 CPU 为每次运行的用户与系统时间之和。

|   轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| -----: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|      1 | Wave 133 |       4.62 |          14.58 |           2.77 |        17.35 | 1,769,865,216 |
|      1 | Wave 134 |       4.67 |          14.53 |           2.81 |        17.34 | 1,686,552,576 |
|      2 | Wave 134 |       4.59 |          14.47 |           2.72 |        17.19 | 1,687,240,704 |
|      2 | Wave 133 |       4.65 |          14.56 |           2.81 |        17.37 | 1,769,816,064 |
|      3 | Wave 133 |       4.68 |          14.59 |           2.87 |        17.46 | 1,770,520,576 |
|      3 | Wave 134 |       4.56 |          14.51 |           2.62 |        17.13 | 1,687,552,000 |
| 中位数 | Wave 133 |       4.65 |          14.58 |           2.81 |        17.37 | 1,769,865,216 |
| 中位数 | Wave 134 |       4.59 |          14.51 |           2.72 |        17.19 | 1,687,240,704 |

墙钟与总 CPU 分别减少 0.06 和 0.18 秒，CPU 距 17.59 秒门槛余 0.40 秒。峰值 RSS 比同场 Wave 133 低 82,624,512 字节，比 Wave 133 验收记录低 310,312,960 字节。相对 Wave 80 固定基线，墙钟和总 CPU 分别增加 1.58 和 2.60 秒。

三轮差异均为 17 个文件改动、33 个文件新增，其中 16 个为 `State` 文件、17 个为初始化器。两版各 4,337 个原始函数文件的路径集合一致。差异清单 SHA-256 为 `26994e5079017b6436d9705ae3b04f538d34b1db5efacbe7948f62af78277eae`。四个唯一性入口 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain`、`uniqueness_memo_write` 在两版每轮均通过 `callValue` 检查。

## 串行回归

|  顺序 | 命令与配置                                              | 实测                                               |
| ----: | ------------------------------------------------------- | -------------------------------------------------- |
|     1 | Compiler `zig build`，ReleaseSafe，空 `stage0`          | 41/41 步                                           |
|     2 | Compiler `zig build test`，ReleaseSafe，Stage 2，四分区 | 33/33 步，372/372 项                               |
|     3 | Pkgs `zig build`，ReleaseSafe，Stage 2，四分区          | 7/7 步                                             |
|     4 | CLI `zig build test`，ReleaseSafe，Stage 2，四分区      | 104/104 步，34/34 项，0 泄漏                       |
|     5 | CLI `zig build`，ReleaseSmall，Stage 2，四分区          | 75/75 步，格式与 lint 复验各 126/126               |
|     6 | `test-verification`，ReleaseSafe，Stage 2               | 72/72 步，公开入口 8/8、枚举 74/74、CLI 场景 20/20 |
| Store | `test-rx-store-loop`，ReleaseSafe，Stage 2              | 73/73 步，8 项 Zig 测试及 1 个 CLI 场景            |
| Store | `test-rx-memory-state`，ReleaseSafe，Stage 2            | 40/40 步，31 项 Zig 测试                           |
| Store | `test-store-reclamation`，ReleaseSafe，Stage 2          | 34/34 步，22 项 Zig 测试                           |

## 产物与交接

全部门禁通过后清理 Wave 133 及 Wave 134 非 Stage 2 临时产物。`.zig-cache/.cleanup-keep` 只登记 `.zig-cache/verification-tmp/wave134/stage2/bin/zxc-bootstrap`，已复核哈希并确认 `NO_SERVE`。验证环境为 Darwin arm64 与 Zig 0.17.1，Git `HEAD` 为 `a0ed10bc3`。

原始日志位于 `/private/tmp/codex-executor-runs/20261130-124419-74759/verification`。
