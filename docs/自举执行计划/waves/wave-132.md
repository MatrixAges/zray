# Wave 132 自举收口

| IDEA          | 本波验收                                                                                                                                         |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| Intent · 目标 | 核验 Store 循环临时分配的生命周期、Genz 模块与 ABI 降低、Compiler 项目分析和格式化、CLI 初始化与分派。                                           |
| Data · 证据   | Git 基线 `6c5b57aa8`、Wave 131 Stage 2、实际用于编译各阶段的生成文件、八份清单与标准 ABI、三轮交错冷基准及串行回归日志。                         |
| Edges · 边界  | 保留受保护路径和 `buildLayers()`。非测试 Zig 增删比最多 0.25，单文件净增最多 50 行，seed 净变不大于 0。步骤 1–5 全部通过后才能清理和切换引导器。 |
| Answer · 验收 | 根构建、`Stage 2 == Stage 3` 自举不动点与清单重生成一致、冷 `main` 总 CPU 中位数低于 17.59 秒、六组回归和三个 Store 目标全部通过。               |

## 集成

- Store 函数的 RX 流程计算临时分配落点，再由 ZX 构造 arena 初始化、迭代重置及结果分配器引用。Store 提交和跨迭代保留的值继续使用长寿命分配器。
- Genz 的 RX 模块流程按序组装声明、排序辅助函数和共享 ABI 类型。Compiler 使用生成的 XML/ZX 排版、类型表和命名调用逻辑。CLI 通过 RX/ZX 组装发布、缓存、检查和包读取的输入。
- 集成修复包含 ZX 类型文件的循环引用、RX 可空分支收窄、两个新接线中的 `u32` 列下标、失效的请求输出类型及两处 Zig ABI 借用。两个下标冲突由赋值类追踪定位，求解器首次将 `u32` 和 `u64` 接到一起的位置分别在比较函数与构造规则，初始诊断指向其他模块的输入构造。

```mermaid
flowchart LR
    CLI[CLI 入口] --> Compiler[Compiler 项目分析与格式化]
    Compiler --> IR[控制流与类型表]
    IR --> Placement[RX 编排及 ZX 分配落点分析]
    Placement --> Generation[Genz 结构化 Zig 生成]
    Generation --> Printer[统一 printer]
    Printer --> App[独立应用或编译器生成模块]
```

```mermaid
flowchart LR
    Host[Store 调用上下文] --> Arena[迭代临时 arena]
    Host --> Owner[长寿命分配器]
    Arena --> Probe[循环谓词与候选计算]
    Probe --> Reset[每轮结束后重置]
    Owner --> Result[返回值与待提交 Store 切片]
    Result --> Setter[授权 setter 写回]
```

## 治理审计

| 指标                                                  |                                             基线 → Wave 132 |
| ----------------------------------------------------- | ----------------------------------------------------------: |
| 业务 `.d.zx` 声明                                     |                                                     51 → 51 |
| CLI / Compiler / Genz / Core / Pkgs / Lint / Std 声明 | 9 / 0 / 6 / 36 / 0 / 0 / 190 → 9 / 0 / 6 / 36 / 0 / 0 / 190 |
| `.d.zx` 文件 / 声明（含 Std）                         |                                         83 / 241 → 83 / 241 |
| `mutable_opaque` / `opaque` 类型                      |                                               2 / 1 → 2 / 1 |
| RX `host.*` / ZX `U32Buffer`                          |                                               0 / 0 → 0 / 0 |
| `.store.rx`（其中非 CLI）                             |                                      138（108）→ 138（108） |
| 授权 setter / 其他 `void` ZX                          |                                           156 / 0 → 156 / 0 |
| `@ptrCast` / `anyopaque`（含构建源码）                |                                         755 / 59 → 754 / 59 |
| Compiler `entries.zig` 独立名称                       |                                                   594 → 590 |

非测试 Zig 新增 241 行、删除 965 行，净减 724 行，增删比 0.24974093。单文件最大净增 10 行，seed 净变为 0。跨 Zig 文件连续五行删增无匹配，未发现 RX/ZX 编排回流。四类禁用写法零新增，Genz 保留 8 处原子读取。`buildLayers()` 及其调用原样保留，受保护路径零差异。`scalarList`、`scratchCallee`、`placementKey` 在 Zig 源码中均无匹配。

全仓核查生成名称、导入别名和构建调用后删除 `ordering_emit`、`shared_abi`、`lowering_workspace_shared`、`state_query_plan` 四个失去调用方的入口，对应 RX/ZX 源依赖继续由仍使用它们的模块解析。其余 8 个未命中直接名称引用的入口在基线中已有相同状态。Tests 单列统计，测试夹具新增 2 个 Store 和 1 处授权 setter，未新增越界用法。

## 三阶段自编译与 Store 生成检查

根 `zig build` 通过 86/86 步。三阶段均采用 ReleaseSmall 和 4 个生成分区，各通过 29/29 步。Stage 1 在启动 Stage 2 前完成 30 秒限时 `main` 冒烟，最终复跑墙钟 5.07 秒，输出 10,481 个文件；三阶段哈希与第一次通过构建时相同。

| 引导器           | SHA-256                                                            |
| ---------------- | ------------------------------------------------------------------ |
| Wave 131 Stage 2 | `72813c94796075e2f5ef6dcbca95b709ad171b6c66c59a84b7737abeeab85dc3` |
| Wave 132 Stage 1 | `d373cc64647c6a75eb24823485c7be09002019b4adddc5a76fb5c09c0ef87144` |
| Wave 132 Stage 2 | `5f594b4db7089ea4ffd3a8ec3d5d1a242e29f813e64346b53f52347eb3d54eaf` |
| Wave 132 Stage 3 | `5f594b4db7089ea4ffd3a8ec3d5d1a242e29f813e64346b53f52347eb3d54eaf` |

**`Stage 2 == Stage 3` 自举不动点通过（SHA-256 同为 `5f594b4d...`）。** Stage 1 由 Wave 131 引导器生成，仍携带旧的分配器接线；Stage 2 由已含本波新 Genz 落点实现的 Stage 1 生成，实际编入构建的 `main`、`execution`、`host` 分别有 103、420、1 个 Zig 文件按新 scratch 分配路径更新（`main` 18 处、`execution` 170 处为临时分配器接线、arena 生命周期与 `zxScratchBacking` 转发），`growth` 逐字节相同；Stage 3 随后与 Stage 2 完全收敛一致。

使用三个 Wave 132 引导器重新生成相同的八份清单和标准 ABI，14,732 个文件逐字节一致。按清单汇总的 SHA-256 为 `57b823ebaa26df5f499908cb18895325535c35476c30f0da4c4d8b19d209d466`。

`packages/test/tests/stores/loop` 使用现有的 `splice` 返回被移除的借用片段来表达测试原有的切片语义。生成的 `store.zig` 中，`shouldScan` 和临时候选计算收到 `zx_iteration_allocator`，每轮结束和退出循环时重置 arena。写入 `pending.store_0` 的切片来自使用 `allocator` 的调用，循环输出也从该分配器创建。

## 冷 `main` 基准

两版 Stage 2 在相同四分区清单上交错运行。每次清空输出和函数缓存。CPU 时间为用户与系统时间之和。

|   轮次 | 引导器   | 墙钟（秒） | 用户 CPU（秒） | 系统 CPU（秒） | 总 CPU（秒） | 峰值 RSS（B） |
| -----: | -------- | ---------: | -------------: | -------------: | -----------: | ------------: |
|      1 | Wave 131 |       4.58 |          14.33 |           2.72 |        17.05 | 1,965,211,648 |
|      1 | Wave 132 |       4.52 |          14.44 |           2.65 |        17.09 | 1,675,608,064 |
|      2 | Wave 132 |       4.61 |          14.47 |           2.73 |        17.20 | 1,678,721,024 |
|      2 | Wave 131 |       4.57 |          14.44 |           2.68 |        17.12 | 1,966,571,520 |
|      3 | Wave 131 |       4.62 |          14.40 |           2.76 |        17.16 | 1,965,178,880 |
|      3 | Wave 132 |       4.61 |          14.56 |           2.68 |        17.24 | 1,676,902,400 |
| 中位数 | Wave 131 |       4.58 |          14.40 |           2.72 |        17.12 | 1,965,211,648 |
| 中位数 | Wave 132 |       4.61 |          14.47 |           2.68 |        17.20 | 1,676,902,400 |

相对同场基线，墙钟增加 0.03 秒，总 CPU 增加 0.08 秒。相对 Wave 80 固定基线 3.01 秒墙钟和 14.59 秒总 CPU，分别增加 1.60 秒和 2.61 秒。距离总 CPU 上限还有 0.39 秒。

两版均生成 10,481 个 Zig 文件，路径集合相同。三轮均为同一组 103 个文件发生变化，每个差异文件的 SHA-256 跨轮次一致，差异清单 SHA-256 为 `14abb8569dbfc1c54655462a26dcabd40d3db8a6e1b84fbad501ee4f7aad4984`。四个唯一性入口 `uniqueness_visit_intake`、`uniqueness_memo_probe`、`uniqueness_result_retain`、`uniqueness_memo_write` 每轮在两版上均定位到 `callValue`。

## 静态检查与串行回归

`git diff --check` 通过，46 个改动 Zig 文件通过 `zig ast-check`。Wave 132 ReleaseSmall CLI 对 227 个 RX/ZX 文件逐一运行 `fmt --check` 和 `lint`，均通过。

| 顺序  | 验收命令与配置                                          | 实测                                               |
| ----- | ------------------------------------------------------- | -------------------------------------------------- |
| 1     | Compiler `zig build`，ReleaseSafe，空 `stage0`          | 41/41 步                                           |
| 2     | Compiler `zig build test`，ReleaseSafe，Stage 2，四分区 | 33/33 步，372/372 项                               |
| 3     | Pkgs `zig build`，ReleaseSafe，Stage 2，四分区          | 7/7 步                                             |
| 4     | CLI `zig build test`，ReleaseSafe，Stage 2，四分区      | 104/104 步，34/34 项，0 泄漏                       |
| 5     | CLI `zig build`，ReleaseSmall，Stage 2，四分区          | 75/75 步，新 CLI 格式与 lint 复验各 227/227        |
| 6     | `test-verification`，ReleaseSafe，Stage 2，默认分区     | 72/72 步，公开入口 8/8、枚举 74/74、CLI 场景 20/20 |
| Store | `test-rx-store-loop`，ReleaseSafe，Stage 2              | 71/71 步，4 项 Zig 测试及 1 个 CLI 场景            |
| Store | `test-rx-memory-state`，ReleaseSafe，Stage 2            | 40/40 步，7 个消费端共 31 项 Zig 测试              |
| Store | `test-store-reclamation`，ReleaseSafe，Stage 2          | 34/34 步，4 个消费端共 22 项 Zig 测试              |

Zig 0.17.1 在三个 Store 生成工具保留 ReleaseSafe 调试信息时收到 `SIGSEGV`，显式选用 LLVM 仍可复现。采用 Compiler 测试已有的 `strip` 配置后，三个生成工具都能编译和执行。循环回归按实际 IR 解开谓词所在的作用域，CLI 输入显式给出可空字段，只读请求的结果在请求存活期间检查。生成的 `zxc_state.zig` 另证实，成功提交的 Request 把 arena 接管到 State 区域，无提交的 Request 释放自身 arena。

## 产物与交接

全部门禁与回归通过后已清理 Wave 131 及 Wave 132 非 Stage 2 临时产物，并将 `.zig-cache/.cleanup-keep` 轮换指向 `.zig-cache/verification-tmp/wave132/stage2/bin/zxc-bootstrap`（已核验 SHA-256 `5f594b4db7089ea4ffd3a8ec3d5d1a242e29f813e64346b53f52347eb3d54eaf`）。确认 `NO_SERVE`。工作区保留待提交改动，`HEAD` 为 `6c5b57aa8`。Darwin arm64，Zig 0.17.1。

原始构建、治理、逐文件差异和计时日志位于 `/private/tmp/codex-executor-runs/20261130-072944-17255/verification`。
