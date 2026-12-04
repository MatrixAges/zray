# Wave 130 自举收口

| IDEA          | 本波验收                                                                                                               |
| ------------- | ---------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 验收 CLI、Compiler、Genz、Core 和 Lint 的正向自举及空引导器构建。                                                      |
| Data · 证据   | Git 基线 `2ec43816e`、Wave 129 Stage 2、Wave 80 固定计时基线、三阶段产物、交错冷基准和串行回归日志。                   |
| Edges · 边界  | Genz 原子读取和分区分析为受保护路径。Zig 单文件净增最多 50 行，seed 净增上限为 0，新增与删除之比上限为 0.25。          |
| Answer · 验收 | 三阶段生成物逐字节一致，冷 `main` CPU 中位数低于 17.59 秒，根构建与六组验证全部通过。验收后仅保留本波 Stage 2 引导器。 |

## 集成

- CLI 的 RX/ZX 负责生成缓存路径、项目库发布、编译诊断定位、归档验收，以及 watch 快照排序、复用和版本判定。文件、归档及进程操作通过既有原生接口执行。
- Compiler 的 RX/ZX 负责 Gateway 路由展开与服务校验、操作数列索引、状态初始化流程和验证查询。验证步数写入调用缓存 Store，由 RX 显式授权提交。求解器交互仍由原生接口执行。
- Genz 将类型与列表扩容声明合入 RX 的类型构建流程，将并行任务和表达式读取输入交给 ZX，并由 RX 决定是否采用缓存的所有权分析结果。Core 在 ZX 中校验保留类型，Lint 复用生成的诊断选择规则。

```mermaid
flowchart LR
    CLI[CLI RX 命令流程] --> Compiler[Compiler RX/ZX]
    CLI --> IO[文件、归档与进程 I/O]
    Compiler --> Store[验证调用缓存 Store]
    Compiler --> Genz[Genz RX/ZX 语法构造]
    Genz --> Printer[统一 Zig printer]
```

```mermaid
flowchart LR
    Inputs[源文件和文件版本] --> Analyze[解析、路由校验和类型分析]
    Analyze --> Types[类型列、操作数和所有权事实]
    Types --> Emit[生成普通 Zig]
    Types --> Verify[符号执行与验证查询]
    Verify --> Steps[更新当前验证步数]
    Verify --> Solver[交付原生求解器]
```

收口移除了四个已无调用方的 Genz 生成入口，保留了内部 RX/ZX 调用。修正了 Gateway 所有者路径、可空值和数值宽度的接线。CLI watch 复用流程只交付需要的观测字段，语义 lint 明确返回诊断字段，归档安装按当前状态枚举处理错误。验证的 Zig 宿主按生成 ABI 的槽位接收步数缓存和表达式交换状态。

## 治理审计

基线为 `2ec43816e`。Zig 统计包含 Lint，RX/ZX 声明与文件计数包含未跟踪源码。

| 指标                                   |                 基线 → Wave 130 |
| -------------------------------------- | ------------------------------: |
| 业务 `.d.zx` 函数声明                  |                         51 → 51 |
| CLI / Compiler / Genz / Core 声明      | 9 / 0 / 6 / 36 → 9 / 0 / 6 / 36 |
| `.d.zx` 文件 / 函数声明（含 Std）      |             83 / 241 → 83 / 241 |
| `mutable_opaque` 类型 / `opaque` 类型  |                   2 / 1 → 2 / 1 |
| RX `host.*` 调用 / ZX `U32Buffer`      |                   0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）              |          139（109）→ 139（109） |
| 授权 setter / 其他 `void` ZX           |               152 / 0 → 153 / 0 |
| `@ptrCast` / `anyopaque`（含构建源码） |             773 / 59 → 758 / 59 |
| `entries.zig` 注册行 / 独立名称        |           639 / 637 → 632 / 630 |

`mutable_opaque` 共出现 3 次，Compiler 1 次、Genz 2 次。`opaque` 共出现 18 次，Compiler 1 次、Genz 14 次、Core 3 次。Genz 保有 8 处原子单元读取。

| 防合并门禁                                   |                           实测 |
| -------------------------------------------- | -----------------------------: |
| 非测试 Zig                                   | **+415 / −1,667，净变 -1,252** |
| 单文件最大 Zig 净增                          |                          **0** |
| seed Zig 净变                                |                       **-260** |
| Zig 新增／删除比                             |                 **0.24895021** |
| RX/ZX 净增                                   |                      **1,360** |
| 新增 Zig 文件 / Store 操作码桥 / RX 编排回退 |                  **0 / 0 / 0** |
| 四类越界新增                                 |              **0 / 0 / 0 / 0** |
| 受保护路径差异                               |                          **0** |

移除了 Compiler 的 `state_seed.zig`、`store_initializers_seed.zig` 与 Genz 的 `types/scratch_seed.zig`。跨 Zig 文件连续五行的删增匹配数为 0，删除的 RX/ZX 文件数为 0。`@ptrCast` 减少 15 处，含 `@ptrCast` 的增删行净减 14 行。

## 三阶段自编译

ReleaseSmall，四个生成分区。Stage 1、2、3 各通过 **29/29** 步。Stage 1 的单清单冒烟在 30 秒限时内完成，耗时 **5.02 秒**，生成 **10,558** 个 Zig 文件。

| 引导器           | SHA-256                                                            |
| ---------------- | ------------------------------------------------------------------ |
| Wave 129 Stage 2 | `03a969e1b0bc97706e98596104b3eb9b651fc26400211fa6ea472202032bab6b` |
| Wave 130 Stage 1 | `51f22e343fb4cbb81b7540c826bc6020d2e66e85614702d0bb87c8cff36f499e` |
| Wave 130 Stage 2 | `51f22e343fb4cbb81b7540c826bc6020d2e66e85614702d0bb87c8cff36f499e` |
| Wave 130 Stage 3 | `51f22e343fb4cbb81b7540c826bc6020d2e66e85614702d0bb87c8cff36f499e` |

构建修复完成后重新构建三阶段，哈希与基准及回归使用的引导器一致。每阶段独立生成八份清单的 Zig 文件和标准 ABI，共 **14,774** 个文件，逐字节一致。按相对路径排序后汇总文件内容哈希，清单汇总 SHA-256 为 `b706664efe0eac68bb13a8743f16b656413dd454790b27fec560f98ed5ffa32a`。

| 清单             | Zig 文件 | 哈希清单 SHA-256                                                   |
| ---------------- | -------: | ------------------------------------------------------------------ |
| `collections`    |       72 | `8c34c83544f45bc28b6ba10545489678e428fa0b4f9addd2ea067ced73093503` |
| `constant_seed`  |       28 | `41bbe03e03ad68d6aa116de6b2042f05c1167449edff0947060b007fc0c1e42c` |
| `execution`      |    3,714 | `837b76ec85a2dbc4f87392bd98941b88d095b87642dceac3e2befcddd6002fda` |
| `growth`         |      172 | `95efbb7c18c2412b41860668602831ad567cd94252f48fb037f528000f836ffc` |
| `host`           |      200 | `fa59c314463ff4b76587949c213791543a4d7df3d47e4e91948fdd32b6ac0df7` |
| `main`           |   10,558 | `29c1caf214045460d7c77337a805da26581ef5b418e9a020d4727fa07377ffc1` |
| `partition_seed` |       14 | `b40e66290974519847b64e7ad10a7c341dc312789ec5f511d08a4f7aeec236bd` |
| `snapshot_seed`  |       15 | `aea4b1e81d94dfad9bb0a335dcc9e28371cb391b17f984296d11bc33dd4be5c8` |
| `standard_abi`   |        1 | `21a42949e6b64c9ddb05146237fa3bd2bb16f4d98355b50a138018d6059404ff` |

## 冷 `main` 基准

两版 Stage 2 顺序交错运行同一份四分区 `main` 清单。每次清空对应的生成目录和函数缓存，CPU 总时间取用户与系统时间之和。

| 轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| ---: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|    1 | Wave 129 |       4.55 |          14.46 |           2.65 |        17.11 | 1,679,441,920 |
|    1 | Wave 130 |       4.55 |          14.31 |           2.72 |        17.03 | 1,691,320,320 |
|    2 | Wave 129 |       4.54 |          14.36 |           2.68 |        17.04 | 1,671,741,440 |
|    2 | Wave 130 |       4.61 |          14.30 |           2.81 |        17.11 | 1,691,074,560 |
|    3 | Wave 129 |       4.52 |          14.40 |           2.64 |        17.04 | 1,674,231,808 |
|    3 | Wave 130 |       4.52 |          14.43 |           2.63 |        17.06 | 1,704,460,288 |

| 中位数   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
| Wave 129 |       4.54 |          14.40 |           2.65 |        17.04 | 1,674,231,808 |
| Wave 130 |       4.55 |          14.31 |           2.72 |        17.06 | 1,691,320,320 |

相对同场 Wave 129，Wave 130 墙钟与总 CPU 中位数分别增加 0.01 秒和 0.02 秒。相对 Wave 80 固定基线的 3.01 秒墙钟和 14.59 秒总 CPU，分别增加 1.54 秒和 2.47 秒。距总 CPU 上限 **0.53 秒**。

三轮均为 **PARITY_EXACT**，每轮 10,558 个 Zig 文件逐字节一致，其中 `original/` 下有 4,315 个规范模块，排除 `.zxc-inputs`。两个版本的每轮 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain` 和 `uniqueness_memo_write` 均通过 `callValue` 入口检查。

## 静态检查与串行回归

`git diff --check` 通过。全部 50 个修改过的现存 Zig 文件通过 `zig ast-check`。验收前的 CLI 和本波 ReleaseSmall CLI 对全部 167 个修改或新增 RX/ZX 文件逐一检查，格式与 lint 各 167/167。

| 顺序               | 验收范围                                                  | 结果                                               |
| ------------------ | --------------------------------------------------------- | -------------------------------------------------- |
| 根构建             | `zig build`                                               | 86/86 步                                           |
| 1 · 安装           | Compiler ReleaseSafe，空 `stage0`                         | 41/41 步                                           |
| 1 · 测试与词法入口 | Compiler ReleaseSafe，空 `stage0`，`test bootstrap-lexer` | 47/47 步，372/372 项                               |
| 2                  | Compiler 测试，ReleaseSafe，Stage 2，四分区               | 33/33 步，372/372 项                               |
| 3                  | Pkgs 构建，ReleaseSafe，Stage 2，四分区                   | 7/7 步                                             |
| 4                  | CLI 测试，ReleaseSafe，Stage 2，四分区                    | 104/104 步，34/34 项，0 泄漏                       |
| 5                  | CLI 构建，ReleaseSmall，Stage 2，四分区                   | 75/75 步，通过新 CLI 逐文件格式与 lint 复验        |
| 6                  | `test-verification`，ReleaseSafe，Stage 2，默认分区       | 72/72 步，公开入口 8/8、枚举 74/74、CLI 场景 20/20 |

空 `stage0` 和 Stage 2 生成的词法入口均为 487 字节，逐字节一致，SHA-256 为 `94b74932a1a437b61bc2d921caa1fce76f02a7a93891afba7d9c467ebbd98d95`。全程设置 `ZXC_RESIDENT_GENERATOR=0`，结束时确认 `NO_SERVE`。

## 产物与交接

前五步通过后清理了 Wave 129 和本波非 Stage 2 临时产物。保留清单只登记 `.zig-cache/verification-tmp/wave130/stage2/bin/zxc-bootstrap`，并复核其 SHA-256 和可执行权限。工作区留在 `2ec43816e`，保留本波待提交改动。

验收环境为 Darwin arm64，Zig 0.17.1。构建、治理、逐文件哈希清单和基准日志保存在 `/tmp/codex-executor-runs/20261129-161325-49277/verification`。
