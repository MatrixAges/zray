# zray 借用中间表达（BIR）、模块摘要早截断缓存与确定性快慢双路径执行方案

> **状态**：已确认（已登记至 [todos_self_hosted.md](todos_self_hosted.md) `BIR-0..4`）  
> **创建日期**：2026-12-23  
> **核心定位**：作为大型项目无标注借用检查编译提速与低峰值内存的确定性底座，同时作为方案四（GPU 微型神经网络 BIR 生成）的唯一可信校验内核（Trusted Computing Base）与统一二进制协议。  
> **前置参考**：[所有权推导论文](所有权推导论文.md) · [Morphic (OOPSLA 2026)](fully_automatic_borrow_inference.pdf) · [MVS (JOT 2022)](mutable_value_semantics.pdf) · [Perceus (PLDI 2021)](perceus.pdf) · [100x RSS 与耗时诊断](perf_rss_100x_diagnosis.md) · [uniqueness 瞬时尖峰诊断](uniqueness_settle_rss_spike_diagnosis.md)

---

## 1. 背景、现状盘点与性能痛点

### 1.1 现有两段式所有权与借用分析链路

当前 `zxc` 对 ZX/RX 源码的无标注所有权与借用分析分为前后两段：

1. **前端所有权合法性检查**：位于 [check.rx](../packages/compiler/src/zx/ownership/check.rx) 与 [check.zig](../packages/compiler/src/zx/ownership/check.zig)，由 [execute.zx](../packages/compiler/src/zx/ownership/runtime/execute.zx) 驱动状态机，基于 [places/model.zx](../packages/compiler/src/zx/ownership/places/model.zx)（`State { Copy, Borrowed, Owned, Loaned, Moved }` 与 `Operation { Assign, Borrow, Freeze }`）及 [facts/model.zx](../packages/compiler/src/zx/ownership/facts/model.zx)（`Forest`）对每个函数体进行控制流与区域快照追踪，最终在 [result.zx](../packages/compiler/src/zx/ownership/result.zx) 输出函数级粗粒度 `Ownership` 与 `stores_owned`。
2. **后端独占与跨调用借用分析**：位于 `packages/genz/src/analysis/uniqueness/`，围绕 [topology/model.zx](../packages/genz/src/analysis/uniqueness/topology/model.zx)（`Bodies`、`Calls`、`Layers`、`Tarjan`）、[order/model.zx](../packages/genz/src/analysis/uniqueness/order/model.zx)（`Nodes { time, finish, region }`、`Region`、`Edge`、`Graph`）、[sites/model.zx](../packages/genz/src/analysis/uniqueness/sites/model.zx)（`held`、`text_held`、`written`、`read`、`out_held`、`Effects`）、[sites/borrow_uses/](../packages/genz/src/analysis/uniqueness/sites/borrow_uses/model.zx)（跨调用观察完成点推导）与 [summaries/model.zx](../packages/genz/src/analysis/uniqueness/summaries/model.zx)（`Cells { guarantees, demands }`），经 [program/run.rx](../packages/genz/src/analysis/uniqueness/program/run.rx) 多轮执行 `Start -> Replay -> Settle -> Demand -> Plan -> Commit -> Done` 并辅以 [replay/shortcut/](../packages/genz/src/analysis/uniqueness/replay/shortcut/model.zx) 复用，最终决定后端生成借用、转移、拷贝还是原地存储复用。
3. **现有模块语义缓存边界**：位于 [semantic_cache.zig](../packages/compiler/src/zx/modules/semantic_cache.zig) 与 [fingerprint/](../packages/compiler/src/inputs/fingerprint/model.zx)，当前按包含 `types`、`nominal_types`、`native_modules` 与 `stores` 在内的完整 `context_digest` 作为缓存键。

### 1.2 实测基线与三大结构性痛点

根据 [perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 与 [uniqueness_settle_rss_spike_diagnosis.md](uniqueness_settle_rss_spike_diagnosis.md) 的实测记录：

- **全冷推断墙钟高**：在 `main.json`（`5,164` 个模块）全冷场景下，推断阶段耗时约 **`5.0–5.6 s`**；
- **复杂控制流引发瞬时 RSS 尖峰**：在 `uniqueness` 拓扑归约优化之前，`packages/lint/src/layout/scan.zx` 这类“多臂分支 + 多列表状态”单函数曾触发 **`126 MB`** 的 `prepare` 瞬时工作集尖峰（优化后仍为 `18.16 MB`）；
- **三大根因**：
    1. **“推断”与“安全验证”紧耦合**：缺少可独立序列化的显式借用证书层（BIR），任何优化、简化或快路径都不敢直接绕过重型多轮迭代器，因为没有单独的线性校验器兜底；
    2. **缺乏基于借用契约的早截断（Early-Cutoff）**：叶模块函数体内部修改（如调整局部变量布局、新增纯只读子操作）往往没有改变函数对外借用/消费契约，但因缺少稳定的函数级借用摘要指纹，极易触发上游大量模块重算；
    3. **全仓同走重型全图流水线**：90% 以上的简单纯函数（无递归 SCC、少量局部绑定、无复杂跨分支别名）与极少数复杂函数被迫走完全相同的工作轮次与内存表构图流程，造成严重的调度与构图开销。

---

## 2. 总体架构

核心思想是将“复杂的借用决策生成”与“严格的安全性检验”彻底解耦，引入 **BIR（Borrow IR）** 作为唯一的显式契约与证明中间表示：

```mermaid
flowchart LR
    IR["ZX Canonical IR 与 Order/Site 列"] --> Cache{"模块级 BIR 摘要缓存命中?"}
    Cache -->|"是 (摘要与输入指纹一致)"| Reuse["直接零拷贝复用 BIR 产物"]
    Cache -->|"否"| Dispatch{"静态复杂度分流 (< 5 us)"}
    Dispatch -->|"简单函数"| Fast["确定性快路径合成器 (20-80 us)"]
    Dispatch -->|"复杂/递归/多臂函数"| Slow["现有精确多轮求解器 (Settle/Demand/Plan)"]
    Fast --> Verify["bir_verify: 线性确定性唯一可信校验内核 O(N)"]
    Verify -->|"通过"| Store["写入 BIR 缓存并比对 summary_digest"]
    Verify -->|"拒收 (附带精确 BirRejectReason)"| Slow
    Slow --> VerifySlow["bir_verify 自校验 / 安全断言"]
    VerifySlow --> Store
    Store -->|"summary_digest 未变"| Cutoff["早截断: 上游模块零重算"]
    Store -->|"summary_digest 变更"| Propagate["沿反向调用图逐层按需传播"]
    Reuse --> Genz["genz 后端直接消费 BIR 生成静态 Zig"]
    Cutoff --> Genz
    Propagate --> Genz
```

**关键架构收益**：

- **编译产物 Zero Runtime**：BIR 仅存在于 `zxc` / `genz` 编译期流水线，绝不引入任何运行时库、动态引用计数框架或解释层；
- **唯一可信校验（Single Trusted Kernel）**：无论提案来自快路径、现有精确求解器还是外部 GPU 模型，都必须通过 `bir_verify` 才允许进入 Zig 代码生成；
- **单向提速且不改语言表面**：ZX/RX 源码继续保持完全无借用标注、无生命周期参数的用户体验。

---

## 3. BIR（Borrow IR）数据模型与列式二进制格式

为契合 `zxc` 现有的平坦列式（SoA）内存架构（对齐 `core/expression_table`、`core/symbol_table`）并兼顾缓存零拷贝读取与方案四 GPU 统一内存共享，BIR 在 `packages/core/src/bir/` 下采用全平坦 `u32`/`u8`/`u64` 列式结构，分为 **对外契约摘要（Layer A）** 与 **函数体内部逐点证书（Layer B）** 两层。

### 3.1 Layer A：`BirSummary`（跨模块接口契约与早截断锚点）

`BirSummary` 只描述函数边界对外部可见的借用、消费与写效应事实，**严格剥离**源码行号、局部变量名、内部临时表达式编号等实现细节：

| 字段             | 类型                      | 语义说明                                                                                                                                                                                               |
| :--------------- | :------------------------ | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `input_modes`    | `SlotMode[]` (`u8`)       | 每个参数根槽位的对外契约：`Copy`（按值复制标量）、`BorrowReadOnly`（全程只读借用）、`BorrowFieldRange`（仅借用特定投影字段区间）、`MoveOwned`（函数消费所有权）、`EscapeRetained`（被捕获/跨调用保留） |
| `return_deps`    | `ReturnDep[]`（稀疏边列） | 每条边 `{ out_slot: u32, in_slot: u32, path_lo: u32, path_hi: u32 }`，对应 [fully_automatic_borrow_inference.pdf](fully_automatic_borrow_inference.pdf) §5.1 的返回值对输入参数借用来源依赖            |
| `field_effects`  | `FieldEffectBits[]`       | 与 `uniqueness/sites/model.zx` 中 `held`、`text_held`、`written`、`read`、`out_held` 及 `return_only`/`borrow_only` 对齐的紧凑位图                                                                     |
| `stores_owned`   | `bool`                    | 与现有 `ownership/result.zx` 一致，标明状态存储是否保持拥有语义                                                                                                                                        |
| `summary_digest` | `[32]u8`                  | 规范序列化上述契约字段后的 BLAKE3 摘要，用于早截断精确比对                                                                                                                                             |

### 3.2 Layer B：`BirBodyCertificate`（函数体逐点证明证书）

`BirBodyCertificate` 锚定 `uniqueness/order/model.zx` 中已建立的程序点序列 `Nodes { time, finish, region }`，给出函数体内每个使用点与容器操作的可验证决策：

| 字段             | 类型                                       | 语义说明                                                                                                                                                                                  |
| :--------------- | :----------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `site_decisions` | `UseDecision[]` (`u8`) + `slot_ids: u32[]` | 每个访问位点（site）的执行决策：`Borrow`（共享借用读取）、`Move`（所有权转移）、`CopyClone`（显式拷贝副本）、`InPlaceReuse`（独占原地复用存储）、`DropAfter`（作用域/最后使用点即刻释放） |
| `borrow_spans`   | `BorrowSpan[]`（列式 `u32`）               | 五元组 `[start_point, end_point, source_slot, path_lo, path_hi]`，标明每一次借用的起止程序点（含 `borrow_uses/completion.zx` 推导出的跨调用观察结束点）与覆盖字段区间                     |
| `join_witnesses` | `JoinWitness[]`                            | 仅在控制流分叉汇聚点（`if` / `match` / `union_match` / `loop` 回边）记录稀疏差分槽位状态，避免在顺序直线块产生冗余记录                                                                    |
| `provenance`     | `Provenance` (`u8`)                        | 标记证书来源：`FastPath`、`ExactSolver` 或 `ExternalProposal`，仅用于诊断统计与反馈过滤，不参与安全性放宽                                                                                 |

### 3.3 二进制编码与零拷贝读取规范

在 `packages/compiler/src/zx/artifact_codec/` 下定义 `BIRv1` 持久化帧格式：

- **帧头（64 字节固定对齐）**：4 字节魔数 `"ZBIR"` + 4 字节版本号 `1` + 函数数/槽位数/区间数等长度计数 + 32 字节整帧 BLAKE3 校验和；
- **列段偏移表**：各列段按 8 字节对齐连续排列，读取时无需按对象构造指针图，直接基于切片视图构造零拷贝只读列（复用 `zx.columns` 模式）；
- **单函数流式粒度**：支持按单函数或单个 SCC 写入和 mmap/切片读取，避免把全仓 5,164 个模块的证书同时常驻堆内存。

---

## 4. `bir_verify`：线性确定性唯一可信校验内核（TCB）

`bir_verify` 位于 `packages/compiler/src/zx/bir/verify/`，是全流程中唯一需要严格形式化审校的核心组件，遵循 [verified_implementation_of_polonius](所有权推导论文.md) 中“验证既定借用与传播事实远比推导更简单、可验证”的工程思想。

### 4.1 复杂度与内存严格上界

- **时间复杂度**：单函数严格 **`O(N_nodes + N_sites + N_spans)`** 线性遍历（外加对 `borrow_spans` 按 `start_point` 的一次计数排序或已排序校验）。
- **空间复杂度**：严格 **`O(N_live_slots)`** 有界可复用 scratch 缓冲，完全基于 `BufferFirstAllocator` 或预分配工作台，**严禁按控制流路径数展开状态**，从根本上杜绝类似 `scan.zx` 曾经出现的超线性工作集膨胀。
- **模块化边界**：校验到函数调用位点时，仅查表读取被调函数的 `BirSummary`（`input_modes` 与 `return_deps`），绝不内联或展开被调函数体。

### 4.2 五条健全性校验规则

1. **结构与索引完整校验**：检验 `BIRv1` 头校验和、所有 `slot_id` / `site_id` / `region_id` / `[start_point, end_point]` 区间均未越界且满足 `start_point <= end_point`。
2. **线性所有权与防重复消费（No Use-After-Move / Double-Free）**：沿 `order` 正向单遍推进，维护每个根槽位及其子路径的状态 `{ LiveOwned, Borrowed(count, max_end), Moved, Dropped }`。一旦在某程序点执行 `Move` 或 `DropAfter`，后续任何路径再访问该槽位立即拒绝。
3. **借用活性与生命周期支配（Morphic §3.4 & §5.1）**：
    - 每个 `BorrowSpan` 的整个 `[start_point, end_point]` 区间内，其 `source_slot` 必须持续处于未移动、未释放且未被写入的状态；
    - 若借用跨越控制流汇聚点，所有前置分支出口状态必须与 `join_witnesses` 一致（任一分支已消费则汇合后不得仍标为可用借用）；
    - 若某借用区间延伸至函数返回点，必须在 `BirSummary.return_deps` 中存在精确对应的 `(out_slot, in_slot, path_lo, path_hi)` 声明，否则禁止通过参数借用逃逸。
4. **MVS / Perceus 静态路径独占检验**：
    - 任何标记为 `InPlaceReuse`（原地修改/复用容器）的位点，必须在复用程序点 `t_reuse` 满足：
        1. 目标根槽位当前拥有独占所有权（非外部共享借用入参，且引用来源未被 `State` / 并行任务 / 未知外部函数捕获）；
        2. 所有覆盖重叠路径 `[path_lo, path_hi]` 的活跃 `BorrowSpan` 的 `end_point` 均严格满足 `end_point <= t_reuse`；
        3. 复用点之后旧的未转移别名不得再被读取。
5. **跨调用摘要一致性检验**：每个调用点实参的 `UseDecision` 与借用区间必须与被调方 `BirSummary.input_modes`、`field_effects` 完全兼容；若实参仅在被调纯读函数中使用且被调 `return_deps` 无返回依赖，允许 `end_point` 精确闭合于该调用的完成程序点 `finish`（继承现有 [eligible.zx](../packages/genz/src/analysis/uniqueness/sites/borrow_uses/eligible.zx) 的安全边界）。

### 4.3 结构化拒绝诊断 `BirRejectReason`

当校验失败时，`bir_verify` 不只返回布尔值，而是输出精确的结构化拒绝记录：

```text
BirRejectReason {
    kind: RejectKind,          // IndexOutOfBounds | UseAfterMove | BorrowOutlivesOwner | ConflictingWrite | NonExclusiveReuse | SummaryMismatch | JoinMismatch
    function_id: u32,
    site_id: u32,
    slot_id: u32,
    conflict_start: u32,
    conflict_end: u32,
}
```

该结构既用于指导后端无感回退到精确求解器，也直接作为方案四离线数据飞轮的高精度负样本监督信号。

---

## 5. 模块级 BIR 摘要早截断缓存（Early-Cutoff）

针对大型项目“改一个底层工具函数导致上千个调用方重算”的痛点，改造 [semantic_cache.zig](../packages/compiler/src/zx/modules/semantic_cache.zig) 与 `packages/compiler/src/inputs/fingerprint/`：

1. **拆分粗粒度依赖指纹**：将现有笼统的 `context_digest` 拆为两层：
    - `type_signature_digest`：仅包含导出类型表、函数签名、原生模块与 `State` 声明签名；
    - `callee_bir_digests[]`：按调用关系有序排列的直接被调函数 `BirSummary.summary_digest` 列表。
2. **Red-Green 早截断传播**：

```mermaid
sequenceDiagram
    participant Dev as "修改 leaf.zx 函数体"
    participant Leaf as "leaf.zx 分析与 BIR"
    participant Cache as "BIR 摘要缓存"
    participant Caller as "上游调用方 (500+ 模块)"

    Dev->>Leaf: "源码摘要变更"
    Leaf->>Leaf: "快路径/求解器重算并经 bir_verify 验证"
    Leaf->>Cache: "计算新 summary_digest"
    alt summary_digest 与旧缓存完全一致
        Cache-->>Caller: "早截断 (Green): 直接跳过所有上游模块重算"
    else summary_digest 发生变化
        Cache->>Caller: "沿 topology/reverse 仅唤醒直接调用方"
        Caller->>Caller: "重算自身 BIR 并再次比对 summary_digest"
    end
```

3. **互递归 SCC 处理**：借助 [tarjan.zx](../packages/genz/src/analysis/uniqueness/topology/tarjan.zx) 将强连通分量（SCC）作为一个不可分缓存单元，内部不动点收敛后对外导出聚合 `SccBirSummary`，确保递归调用链上的摘要依然支持对外早截断。

---

## 6. 确定性快慢双路径（Fast-Path Synthesizer + Exact Fallback）

### 6.1 静态分流判定（`< 5 微秒`）

进入未命中缓存的函数分析时，先按现有静态元数据执行极轻量的准入检查：

- 不属于多函数互递归 SCC（`!topology.in_scc`）；
- 函数体内无高阶闭包/异步回调捕获可变槽位；
- 活跃引用/容器根槽位数 `<= 32`；
- 控制流嵌套深度 `<= 6` 且不含跨多层循环的复杂字段动态别名重绑。

满足以上条件的函数（预计覆盖常见业务、工具与数据访问函数的 80%–90%）进入**快路径**；否则直接进入**慢路径（现有精确多轮求解器）**。

### 6.2 快路径单遍合成算法（目标 `20–80 微秒/函数`）

快路径不构建全局图、不运行多轮不动点，而是分 4 个线性步骤直接合成 `BirBodyCertificate` 与 `BirSummary`：

1. **逆向单遍扫描最后使用点（Perceus §2.2）**：按 `order.nodes` 逆序扫描，用固定大小的 `u64` 位掩码记录每个槽位在各个分支作用域的最后一次使用程序点 `last_use[slot]`；
2. **启发式指派入参与局部变量模式**：
    - 未出现在任何写/移动/逃逸位置的输入槽位默认标为 `BorrowReadOnly`；
    - 在 `last_use` 之后无任何引用且作为拥有值消费/返回的槽位标为 `Move`；
    - 只读访问点标为 `Borrow`，若其位于纯读被调函数实参位且被调 `BirSummary` 承诺不保留，则 `BorrowSpan.end_point` 直接对齐该调用的 `finish` 点；
3. **局部独占原地复用判定**：在最后使用点之后的唯一写入位点，若此时目标槽位无活跃借用位图冲突，直接试探性标记为 `InPlaceReuse`；
4. **送入 `bir_verify`**：如果快路径局部启发式在某个复杂分支汇合处失手，`bir_verify` 会在微秒级精准拦截并无缝回落到现有慢路径求解器，**绝对不向用户暴露任何假报错**。

### 6.3 性能质量防线（避免“快路径用多拷贝糊弄校验”）

由于在冲突点插入 `CopyClone` 总是更容易通过安全性校验，必须设立明确的质量护栏防止退化：

- **开发/调试构建（`Debug` / 默认开发检查）**：只要快路径通过 `bir_verify` 且未在循环体（`loop_depth > 0`）内新引入任何 `CopyClone`，即直接采纳，换取极致的编辑-编译反馈速度；
- **发布优化构建（`ReleaseSmall` / `ReleaseFast` / 基准测试）**：快路径若在循环内产生 `CopyClone`、或未能对存在更新操作的容器触发 `InPlaceReuse`，**主动放弃快路径结果并升级交由精确求解器**（或方案四的 GPU 优化器）处理，保证优化产物的运行时零拷贝质量绝不打折。

---

## 7. 分阶段实施路线、并行轨道与验收指标

严格遵循 [AGENTS.md](../AGENTS.md)“先小切片试点验证，再扩面推广”及“单次提交聚焦独立模块、严格互斥 `--owns`”原则：

| 里程碑      | 核心交付                                                                         | 互斥目录（`--owns` 划分）                                                        | 试点范围与硬验收指标                                                                                                                                                                |
| :---------- | :------------------------------------------------------------------------------- | :------------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **`BIR-0`** | BIR 数据模型、BLAKE3 `summary_digest` 与 `BIRv1` 零拷贝编解码                    | `packages/core/src/bir/`、`packages/compiler/src/zx/artifact_codec/`             | 编码/解码往返逐字节一致；零堆碎片（单切片往返零泄漏计数断言通过）                                                                                                                   |
| **`BIR-1`** | `bir_verify` 校验内核 + 现有 `uniqueness` 结果导出适配器（Shadow Mode 影子校验） | `packages/compiler/src/zx/bir/verify/`、`packages/compiler/tests/ownership/`     | 先在 `test-ownership-contracts`（142 项）、`calc.zx` 与 `lint/layout/scan.zx` 试点：**合法产物 100% 通过 + 20 类故障注入（Use-After-Move / 越界借用 / 非独占复用等）100% 精准拦截** |
| **`BIR-2`** | `genz` 消费适配器（Zig 代码生成直读 `BirBodyCertificate` / `BirSummary`）        | `packages/genz/src/analysis/uniqueness/`                                         | 6 清单 `ownership-audit total=0`；`main` 与 `execution` 生成 `.zig` 文件与基线**逐字节一致**；代表性运行分配次数零回退                                                              |
| **`BIR-3`** | 模块级 `BirSummary` 早截断缓存接入                                               | `packages/compiler/src/zx/modules/`、`packages/compiler/src/inputs/fingerprint/` | 在 `main.json`（`5,164` 模块）模拟叶模块函数体微调（不改签名与借用契约）：**上游重算跳过率 >= 95%**，暖增量构建耗时显著收敛                                                         |
| **`BIR-4`** | 确定性快慢双路径落地与 Release 拷贝护栏                                          | `packages/compiler/src/zx/bir/fast_path/`、`packages/compiler/src/zx/ownership/` | 全冷 `main.json` 推断耗时目标压降 **`>= 40%`**（`5.0–5.6 s` 向 `<= 2.5–3.0 s` 推进），`uniqueness` 峰值 RSS 无尖峰回退，快路径命中率 >= 75%，全仓生成物与基线语义/性能等价          |

### 风险与预案

1. **缓存版本漂移风险**：任何 `BIRv1` 语义或 `bir_verify` 规则变更必须同步递增 schema 版本号并参与缓存键摘要计算，防止旧证书跳过新校验。
2. **SCC 拆分变动风险**：当文件移动或调用关系调整改变 Tarjan SCC 划分时，SCC 标识必须按强连通成员哈希集合计算，避免索引错位导致错误命中。
3. **快路径隐蔽多拷贝风险**：`BIR-4` 验收必须对比“开启快路径”与“全走慢路径”在全仓基准上的动态拷贝与分配计数，任何发布模式下引入额外循环拷贝的样例均触发降级修复。
