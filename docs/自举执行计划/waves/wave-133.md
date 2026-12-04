# Wave 133 自举收口（已验收）

| IDEA          | 本波验收                                                                                                                           |
| ------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 核验 Store 稀疏列复用、Compiler 的导入和发布流程、Genz 的错误来源收集及模块生成自举。                                              |
| Data · 证据   | Git 基线 `986b2f705`、Wave 132 Stage 2、三阶段产物、交错冷基准、Store 生成源码与串行测试日志。                                     |
| Edges · 边界  | 受保护路径零差异，保留 `buildLayers()`。生产 Zig 增删比不超过 0.25，单文件净增不超过 50 行，seed 净变不大于 0。                    |
| Answer · 验收 | 根构建、Stage 2 与 Stage 3 二进制字节一致、三阶段重生成一致、冷 `main` 总 CPU 中位数低于 17.59 秒、六组回归和三个 Store 目标通过。 |

## 集成

- Compiler 将库入口选择、分区输出清点、产物函数映射、原生接口缓存恢复和项目导入选择集中到 RX/ZX。可空类型推导与符号验证中的临时状态由 RX 流程传递。
- Genz 将错误来源收集、原生导入声明及并行分配器声明接入 RX/ZX。Store 稀疏修改由生成的 Request 检查当前对象版本，适配器按调用映射逐层转交槽位。只写适配器维持原有字段布局。
- 集成修复补齐了四个内部包引用、可空分支收窄、整数宽度与原生枚举转换。稀疏对象检查允许选中的更新表达式按原顺序求值，随后按写入接口分别发布表达式、语句和字段。生成指纹升为 `v92`，隔离本次验收前生成的旧代码。

```mermaid
flowchart LR
    RX[RX 导入、分析和发布] --> ZX[ZX 借用视图和处理规则]
    ZX --> IR[类型、函数和 Store IR]
    IR --> Genz[Genz 结构化生成]
    Genz --> Printer[统一 Zig printer]
    Printer --> Native[编译器与应用产物]
```

```mermaid
flowchart LR
    Input[Store setter 输入] --> Slot[逐层映射槽位并校验对象版本]
    Slot --> Prepare[校验索引、容量与结果]
    Prepare --> Reuse[独占且容量充足时复用列]
    Prepare --> Detach[快照存活或容量不足时分离列]
    Reuse --> Region[校验提交并准备 Region]
    Detach --> Region
    Region --> Publish[写入元素后发布对象和所有权]
```

## 治理审计

| 指标                                                  |                                             基线 → Wave 133 |
| ----------------------------------------------------- | ----------------------------------------------------------: |
| 业务 `.d.zx` 声明                                     |                                                     51 → 51 |
| CLI / Compiler / Genz / Core / Pkgs / Std / Lint 声明 | 9 / 0 / 6 / 36 / 0 / 190 / 0 → 9 / 0 / 6 / 36 / 0 / 190 / 0 |
| `.d.zx` 文件 / 声明（含 Std）                         |                                         83 / 241 → 83 / 241 |
| `mutable_opaque` / `opaque` 类型                      |                                               2 / 1 → 2 / 1 |
| RX `host.*` / ZX `U32Buffer`                          |                                               0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）                             |                                      138（108）→ 136（106） |
| 授权 setter / 其他 `void` ZX                          |                                           156 / 0 → 154 / 0 |
| `@ptrCast` / `anyopaque`（含构建源码）                |                                         754 / 59 → 754 / 59 |
| Compiler 独立生成入口                                 |                                                   590 → 578 |

生产 Zig 新增 258 行、删除 1,071 行、净减 813 行，增删比 0.24089636。单文件最大净增 4 行，seed 净变为 0。跨文件连续五行删增没有匹配。逐项核对新增 Zig 接线和被移除的 RX/ZX 后确认零回流。四类越界写法零新增，Genz 保留 8 处原子读取。`buildLayers()` 及其调用保留，受保护路径差异为空。

全仓核查后移除 12 个本波失去调用方的生成入口。其余基线中缺少直接导入别名的入口仍用于 Lint 构建、分区驱动或 RX 依赖。Tests 单列核算。Store 循环夹具继续使用两个对象，授权 setter 从 1 处增至 3 处，越界写法零新增。

移除的入口为 `artifact_body_publish`、`artifact_external_record`、`native_interface_load`、`native_restore_publish`、`semantic_restore_publish`、`semantic_cache_native_fingerprint`、`output_inventory`、`output_originals`、`function_error_sources`、`parallel_allocator_alias`、`native_imports`、`select_symbolic_value`。

## 三阶段自编译与 Store 生成检查

根 `zig build` 通过 86/86 步。ReleaseSmall 四分区三阶段各通过 29/29 步。Stage 1 在启动 Stage 2 前完成 30 秒限时 `main` 冒烟，墙钟 6.99 秒，生成 10,493 个 Zig 文件。

| 引导器           | SHA-256                                                            |
| ---------------- | ------------------------------------------------------------------ |
| Wave 132 Stage 2 | `5f594b4db7089ea4ffd3a8ec3d5d1a242e29f813e64346b53f52347eb3d54eaf` |
| Wave 133 Stage 1 | `762cffa9820030dbc86bc9d833819a5a6ad37d0de2521438108124bf3ce4e08d` |
| Wave 133 Stage 2 | `b3fda7f5ccb8fef8654daf6276a6bc15f22adecdea074d4e9e407cc3b4a79bc6` |
| Wave 133 Stage 3 | `b3fda7f5ccb8fef8654daf6276a6bc15f22adecdea074d4e9e407cc3b4a79bc6` |

**Stage 2 与 Stage 3 的哈希和 `cmp` 均通过。** Stage 1 由 Wave 132 的 Genz 生成，Stage 2 纳入本波 Genz 对生成 Zig 的修改。使用三个 Wave 133 引导器重生成同样的八份清单和标准 ABI，共 14,830 个文件逐字节相同。按清单汇总的 SHA-256 为 `0951e8b46afbf624fee5d681c959a9cf199c6570119a9502ca1b69fb96cf338a`。

Store 循环的两份稀疏 setter 产物先查询适配后的槽位，再比对对象版本、底层地址和容量。容量足够时直接取用原列。容量不足或快照仍存活时，仅复制被修改列的前缀，未修改列继续借用原存储。生成的 `zxObserveStore` 在快照读取时清除该槽的容量凭据。`Request.execute` 的凭据从空值开始，退出时清除。

生成代码在预备提交前完成索引、长度溢出、容量、替换值和返回值求值。生成的 `zxCommitPrepared` 先校验变更并准备 Region，再写元素、登记新版本并发布对象。首次写元素之后没有 `try` 或分配。运行断言覆盖有余量的写入和追加、容量耗尽分离、活跃快照和子切片隔离、第二次编辑失败及 Region 注册失败时的对象和 Region 根保持。

## 冷 `main` 基准

两版 Stage 2 对同一四分区清单交错运行。每次清空输出及函数缓存。总 CPU 为用户与系统时间之和，峰值 RSS 以字节记录。

|   轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| -----: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|      1 | Wave 132 |       4.68 |          14.64 |           2.85 |        17.49 | 1,747,288,064 |
|      1 | Wave 133 |       4.73 |          14.57 |           2.85 |        17.42 | 1,997,553,664 |
|      2 | Wave 133 |       4.77 |          14.79 |           2.85 |        17.64 | 2,001,797,120 |
|      2 | Wave 132 |       4.65 |          14.68 |           2.70 |        17.38 | 1,749,417,984 |
|      3 | Wave 132 |       4.66 |          14.61 |           2.74 |        17.35 | 1,750,499,328 |
|      3 | Wave 133 |       4.58 |          14.53 |           2.66 |        17.19 | 1,995,784,192 |
| 中位数 | Wave 132 |       4.66 |          14.64 |           2.74 |        17.38 | 1,749,417,984 |
| 中位数 | Wave 133 |       4.73 |          14.57 |           2.85 |        17.42 | 1,997,553,664 |

相对同场 Wave 132，墙钟增加 0.07 秒，总 CPU 增加 0.04 秒，峰值 RSS 中位数增加 248,135,680 字节。相对 Wave 80 固定基线 3.01 秒墙钟和 14.59 秒总 CPU，分别增加 1.72 秒和 2.83 秒。总 CPU 中位数距 17.59 秒门槛还有 0.17 秒，第二轮达到 17.64 秒。计时覆盖包含错误来源收集在内的整个 `main` 生成流程。

两版都生成 10,493 个 Zig 文件，路径集合相同。三轮均为同一组 104 个文件发生内容变化，差异文件的哈希逐轮相同。差异清单 SHA-256 为 `7aabb86fe80995427ac1953ae7c44782c1b4145e94d48dacbe2398628bd6281a`。逐文件差异包含本波的 Store 适配、观察、槽位解析和预备提交生成。唯一性入口 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain`、`uniqueness_memo_write` 在两版的三轮产物中都通过 `callValue` 检查。

## 静态检查与串行回归

`git diff --check` 通过，40 个改动 Zig 文件通过 `zig ast-check`。205 个 RX/ZX 文件先通过基线 CLI 检查，再用本波 ReleaseSmall CLI 逐文件复验 `fmt --check` 与 `lint`。

| 顺序  | 验收命令与配置                                          | 实测                                               |
| ----- | ------------------------------------------------------- | -------------------------------------------------- |
| 1     | Compiler `zig build`，ReleaseSafe，空 `stage0`          | 41/41 步                                           |
| 2     | Compiler `zig build test`，ReleaseSafe，Stage 2，四分区 | 33/33 步，372/372 项                               |
| 3     | Pkgs `zig build`，ReleaseSafe，Stage 2，四分区          | 7/7 步                                             |
| 4     | CLI `zig build test`，ReleaseSafe，Stage 2，四分区      | 104/104 步，34/34 项，0 泄漏                       |
| 5     | CLI `zig build`，ReleaseSmall，Stage 2，四分区          | 75/75 步，新 CLI 格式与 lint 复验各 205/205        |
| 6     | `test-verification`，ReleaseSafe，Stage 2，默认分区     | 72/72 步，公开入口 8/8、枚举 74/74、CLI 场景 20/20 |
| Store | `test-rx-store-loop`，ReleaseSafe，Stage 2              | 73/73 步，8 项 Zig 测试及 1 个 CLI 场景            |
| Store | `test-rx-memory-state`，ReleaseSafe，Stage 2            | 40/40 步，31 项 Zig 测试                           |
| Store | `test-store-reclamation`，ReleaseSafe，Stage 2          | 34/34 步，22 项 Zig 测试                           |

## 产物与交接

全部门禁与回归通过后清理 Wave 132 和 Wave 133 非 Stage 2 临时产物。`.zig-cache/.cleanup-keep` 仅登记 `.zig-cache/verification-tmp/wave133/stage2/bin/zxc-bootstrap`，已复核哈希。确认 `NO_SERVE`。工作区保留待提交改动，`HEAD` 为 `986b2f705`。验证环境为 Darwin arm64 和 Zig 0.17.1。

原始构建、治理、逐文件差异、Store 生成片段与基准日志位于 `/private/tmp/codex-executor-runs/20261130-093856-44618/verification`。
