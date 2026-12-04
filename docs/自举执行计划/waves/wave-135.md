# Wave 135 自举收口（已验收）

| IDEA          | 本波验收                                                                                                                                                               |
| ------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 让 Store 按源码顺序准备和提交多列编辑，让唯一性流求解使用生成的 `State` 和 `Request`。收口 Genz、Compiler 和 CLI 的 RX/ZX 迁移。                                       |
| Data · 证据   | Git 基线 `afbef8d7e`、Wave 134 Stage 2、八份构建清单、三阶段产物、0 和 4 分区请求探针、交错冷基准与串行回归日志。                                                      |
| Edges · 边界  | 保持既有 ABI 与借用关系。生产 Zig 增删比最多 0.25，单文件净增最多 50 行，seed 净变不大于 0，受保护路径零差异。                                                         |
| Answer · 验收 | 三阶段自编译及清单重生成通过，Stage 2 和 Stage 3 二进制一致，两种分区配置的 `State` 请求可运行。冷 `main` 通过墙钟与 CPU 门槛，根构建、六套回归和三个 Store 目标通过。 |

## 集成

- Store 提交先按源码顺序准备所有编辑，在写入前完成边界检查、分配和返回值求值。缓冲循环复用仍独占的列容量。`bool[][]` 写入只替换外层行描述符，未修改的行继续共享原有数据。
- `uniqueness_flow_solve` 通过生成的 `entry.State` 初始化行与保留事实，再由 `Request` 驱动分层或递归求解。RX 编排遍历、行发布及 memo 记录收集，ZX 负责计算与更新。结果离开请求 arena 前转入调用方所有的存储。
- Genz 将调用、迭代转换、投影、函数前导和作用域绑定逻辑接入 RX/ZX。Compiler 迁移语句遍历、推导、入口发布、模块缓存和验证逻辑。CLI 将工具链探测和清单物化接入既有 RX/ZX 流程。
- 串行联编定位了循环候选和变换索引的整数宽度、返回转换的可空分支，以及直接传入循环初值等问题。前导 AST 发布使用已有 `ast_rows` 宿主接口，因此入口移到 `execution` 清单。分区根渲染保留原有 ABI 视图转换。移除失去调用方的独立生成入口。
- Store 回归复现了同一请求的三列复用失效。增长准备复制了已确认只借用的 Store 对象，使提交无法识别其原地址。对这类读取保留原描述符，提交即可复用已取得独占权的列。

```mermaid
flowchart LR
    Values["同次请求的有序编辑"] --> Prepare["计算下标、容量和返回值"]
    Prepare --> Reserve["为改动列预留存储"]
    Reserve --> Publish["按源码顺序提交"]
    Publish --> Slots["更新外层行描述符"]
    Slots --> Borrow["保留未改行的借用"]
```

```mermaid
flowchart LR
    IR["函数与类型列"] --> Request["生成的 State 和 Request"]
    Request --> Walk["RX 分层或递归遍历"]
    Walk --> Compute["ZX 计算唯一性事实"]
    Compute --> Store["Store 行与保留事实"]
    Store --> Walk
    Store --> Result["调用方结果和 memo 记录"]
```

## 静态与治理审计

`git diff --check` 通过。46 个 Zig 文件通过 `ast-check`，224 个 RX/ZX 文件逐一通过 `fmt --check` 和 `lint`。范围包含未跟踪源码。

| 指标                                                |                     基线 → Wave 135 |
| --------------------------------------------------- | ----------------------------------: |
| 生产 Zig 新增 / 删除 / 净变 / 增删比                | +370 / −1,487 / −1,117 / 0.24882313 |
| 单文件最大 Zig 净增 / seed 净变 / 新增生产 Zig 文件 |          +2（`growth.zig`） / 0 / 0 |
| CLI / Compiler / Genz 生产 Zig 净变                 |                   −38 / −371 / −708 |
| `@ptrCast` / `anyopaque`                            |                 744 / 59 → 724 / 59 |
| `mutable_opaque` / `opaque` 类型声明                |                       2 / 1 → 2 / 1 |
| 业务 `.d.zx` 声明 / 含 Std 声明                     |                 51 / 241 → 51 / 241 |
| RX `host.*` / ZX `U32Buffer`                        |                       0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）                           |              136（106）→ 132（102） |
| `void` ZX（授权 setter / 纯校验 / 其他）            |           154 / 1 / 0 → 154 / 1 / 0 |
| Compiler 独立生成入口（八份清单按名称去重）         |                           566 → 553 |

表中单个数字表示基线和本波相同。`mutable_opaque` 和 `opaque` 按源码词数与类型声明分别统计。

| 包       | `mutable_opaque` 词 / 类型 | `opaque` 词 / 类型 | 业务 / Std 声明 | 声明文件 | RX `host.*` | `U32Buffer` |   Store | `void` 授权 / 校验 / 其他 | 原子读取 |
| -------- | -------------------------: | -----------------: | --------------: | -------: | ----------: | ----------: | ------: | ------------------------: | -------: |
| CLI      |                      0 / 0 |              0 / 0 |           9 / 0 |       22 |           0 |           0 |      30 |                38 / 0 / 0 |        0 |
| Compiler |                      1 / 0 |              1 / 0 |           0 / 0 |        6 |           0 |           0 | 75 → 72 |           70 → 67 / 0 / 0 |        0 |
| Genz     |                      2 / 2 |             14 / 0 |           6 / 0 |       22 |           0 |           0 | 30 → 29 |           45 → 48 / 1 / 0 |        8 |
| Core     |                      0 / 0 |              3 / 1 |          36 / 0 |       10 |           0 |           0 |       0 |                 0 / 0 / 0 |        0 |
| Pkgs     |                      0 / 0 |              0 / 0 |           0 / 0 |        0 |           0 |           0 |       1 |                 1 / 0 / 0 |        0 |
| Std      |                      0 / 0 |              0 / 0 |         0 / 190 |       23 |           0 |           0 |       0 |                 0 / 0 / 0 |        0 |

`audit_wave.py --base HEAD --check-serve --verbose` 报告 `AUDIT=PASS`。四类越界写法零新增，受保护的 `genz/analysis/uniqueness/atomic` 无差异，跨生产 Zig 文件的连续五行移动核查无匹配。Compiler 和 Genz 的 `@ptrCast` 各减 4 和 16 处。

## 三阶段与 ABI

ReleaseSmall 四分区 Stage 1、Stage 2、Stage 3 各通过 29/29 步。Stage 1 在启动 Stage 2 前完成 30 秒限时的 `main` 冒烟，用时 4.97 秒，生成 10,429 个 Zig 文件。

| 引导器                    | SHA-256                                                            |
| ------------------------- | ------------------------------------------------------------------ |
| Wave 134 Stage 2          | `d87fc996371773c57cba9fea5fbcb85c1b2a8794cc74923e5e972136658f44e4` |
| Wave 135 Stage 1          | `cc55c48dd6068533877af547ccbeb6b1f46bf427b5a8e2082fd9bad8c9841b5f` |
| Wave 135 Stage 2、Stage 3 | `bdd050e96b4fa8254e8b8b33e973cf0a1d324572511dfcd0e00377756511da42` |

Stage 2 和 Stage 3 通过二进制 `cmp`。三个引导器对八份构建清单和标准 ABI 输出的 15,043 个 Zig 文件逐字节一致，`.zxc-files` 也逐份一致。`.zxc-inputs` 含运行中引导器的二进制指纹，Stage 2 与 Stage 3 的记录一致，Stage 1 的记录随其二进制变化。生成清单的汇总 SHA-256 为 `ef8472edda5818a77fdd59be573e5aee961b78fb22f28c74f0211b67bb960293`。

| 清单                       | Zig 文件数 | 文件哈希清单的 SHA-256                                             |
| -------------------------- | ---------: | ------------------------------------------------------------------ |
| `collections`              |         72 | `13fb607251539f68188f89745889867f4c78aef3d394359cdaf6d0b74f43c340` |
| `constant_seed`            |         28 | `b91367f956b41e5004f9ccb3b40a6a2ee5f7446b3a7ab771abd79d447b370d65` |
| `execution`                |      4,124 | `64d69622272a1037b511d39b0f3cded680b3d188d32eda1b24036d71d569639d` |
| `growth`                   |        156 | `389e73fed85dc17b0bd60f98798ec05051b7769101fe5fcb7f0f5c522d4d9141` |
| `host`                     |        204 | `32435b13269d50b3a901b7c77a30471b1a89961baea5962f282b57c0a4120289` |
| `main`                     |     10,429 | `9a0c5eb0f3a697f416533819081c5b5d49da4e68af20e27b8a620f1ba2c6a414` |
| `partition_seed`           |         14 | `04b3bf3f3ed65f3101c572cfa000666df10b31a77aad856ec4bc7ea2d548447f` |
| `snapshot_seed`            |         15 | `84a803d15a84b9509685f2383eb24b48706d68303584e7afea53ed18844348fc` |
| `standard_abi`（文件本体） |          1 | `21a42949e6b64c9ddb05146237fa3bd2bb16f4d98355b50a138018d6059404ff` |

`uniqueness_flow_solve.State` 在 0 和 4 分区各生成两份源码 Store 初始化器。两种构建均通过 ReleaseSafe 编译、静态链接和请求探测，各 1/1。探测包含初始化、请求执行、空输入结果与释放。

## 冷 `main` 基准

Wave 134 和 Wave 135 的 Stage 2 交错生成同一份四分区 `main`，每轮分别清空输出和函数缓存。计时覆盖生成器执行。总 CPU 为每次运行的用户与系统时间之和。

|   轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| -----: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|      1 | Wave 134 |       4.62 |          14.38 |           2.75 |        17.13 | 1,932,853,248 |
|      1 | Wave 135 |       4.61 |          14.49 |           2.66 |        17.15 | 2,507,194,368 |
|      2 | Wave 135 |       4.67 |          14.46 |           2.79 |        17.25 | 2,515,763,200 |
|      2 | Wave 134 |       4.66 |          14.43 |           2.82 |        17.25 | 1,930,756,096 |
|      3 | Wave 134 |       4.59 |          14.31 |           2.77 |        17.08 | 1,931,739,136 |
|      3 | Wave 135 |       4.63 |          14.46 |           2.72 |        17.18 | 2,515,238,912 |
| 中位数 | Wave 134 |       4.62 |          14.38 |           2.77 |        17.13 | 1,931,739,136 |
| 中位数 | Wave 135 |       4.63 |          14.46 |           2.72 |        17.18 | 2,515,238,912 |

相对同场 Wave 134，墙钟 +0.01 秒、总 CPU +0.05 秒。相对 Wave 134 验收记录 4.59 秒 / 17.19 秒，墙钟 +0.04 秒、总 CPU −0.01 秒。相对 Wave 80 固定基线 3.01 秒 / 14.59 秒，墙钟 +1.62 秒、总 CPU +2.59 秒。距 CPU 红线 17.59 秒尚有 0.41 秒。峰值 RSS 中位数较同场 Wave 134 增加 583,499,776 字节。

两版各输出 10,429 个 Zig 文件，每轮都有 118 个同路径文件改动，新增与删除均为 0。差异包含 74 个根目录文件与 44 个 `original/` 文件。两版的 4,283 个原始函数模块路径集合一致。三轮差异清单 SHA-256 均为 `2b4a0654f703ae3bee13f334a121b62f552b362497a5aa8784e31477d447556c`。

## 串行回归

|  顺序 | 命令与配置                                              | 实测                                               |
| ----: | ------------------------------------------------------- | -------------------------------------------------- |
|    根 | 根 `zig build`，ReleaseSafe，Stage 2，四分区            | 74/74 步                                           |
|     1 | Compiler `zig build`，ReleaseSafe，空 `stage0`          | 41/41 步                                           |
|     2 | Compiler `zig build test`，ReleaseSafe，Stage 2，四分区 | 33/33 步，372/372 项                               |
|     3 | Pkgs `zig build`，ReleaseSafe，Stage 2，四分区          | 7/7 步                                             |
|     4 | CLI `zig build test`，ReleaseSafe，Stage 2，四分区      | 104/104 步，34/34 项，0 泄漏                       |
|     5 | CLI `zig build`，ReleaseSmall，Stage 2，四分区          | 75/75 步，格式与 lint 复验各 224/224               |
|     6 | `test-verification`，ReleaseSafe，Stage 2               | 72/72 步，公开入口 8/8、枚举 74/74、CLI 场景 20/20 |
| Store | `test-rx-store-loop`，ReleaseSafe，Stage 2              | 75/75 步，13 项 Zig 测试及 1 个 CLI 场景           |
| Store | `test-rx-memory-state`，ReleaseSafe，Stage 2            | 43/43 步，36 项 Zig 测试                           |
| Store | `test-store-reclamation`，ReleaseSafe，Stage 2          | 37/37 步，27 项 Zig 测试                           |

## 产物与交接

三阶段、基准和回归通过后，清理 Wave 134 和 Wave 135 的临时产物。`.zig-cache/.cleanup-keep` 已登记 `.zig-cache/verification-tmp/wave135/stage2/bin/zxc-bootstrap`，保留产物的哈希已复核，确认 `NO_SERVE`。验收环境为 Darwin arm64 与 Zig 0.17.1。Git `HEAD` 为 `afbef8d7e`。

原始日志位于 `/private/tmp/codex-executor-runs/20261130-151519-9862/verification`。
