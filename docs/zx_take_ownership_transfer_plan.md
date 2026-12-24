# 零新语法对齐 Blood 内存、耗时与产物体积实施方案（`TK-0..4`）

> **状态**：过渡前置方案（用户随后于 2026-12-24 进一步拍板唯一新增语法特性 **`inout` 可变值语义终局方案 `MVS-0..7`**，详见 [zx_inout_mutable_value_semantics_plan.md](zx_inout_mutable_value_semantics_plan.md)；本文中 `TK-1` 嵌套容量保真/可回收分配器贯通与 `TK-4` 合并重复释放分析瘦身作为零语法即时底座保留，`TK-2` `Map.delete` 二元组过渡写法在 `MVS-3` `inout` 单次探测槽位投影落地后自然由 `inout` 接管）
> **创建日期**：2026-12-24
> **核心定位**：不新增任何语法关键字、不污染前端类型系统与 30+ 份 IR 表，先通过手写生成 Zig 原型（`TK-0`）实测验证，再从**嵌套容器元素容量保真、可回收分配器全链路接线、现有 `Map.delete(k)` 二元组独占容量移交（协同 `BT-21` 单次探测 `upsert`）、以及合并重复释放分析为编译器瘦身**四个根因切入，让耗时、峰值内存与产物体积三项同时对齐 Blood。
> **关联文档**：[Blood as Teacher](blood_as_teacher.md) · [Blood 基准 Skill](../skills/blood-as-teacher/SKILL.md) · [ZX 设计文档](zx_design_doc.md) · [BIR 方案](zx_bir_summary_fastpath_plan.md) · [根目录 SKILL.md](../SKILL.md)

---

## 1. 复盘结论：为什么撤回新增 `take(x)` 语法关键字

对 [alloc_churn_mixed.zx](../skills/blood-as-teacher/zray_bench/rows/alloc_churn_mixed.zx)、[nested_map_vec_mut.zx](../skills/blood-as-teacher/zray_bench/rows/nested_map_vec_mut.zx)、[str_push.zx](../skills/blood-as-teacher/zray_bench/rows/str_push.zx)、[forest_lru.zx](../skills/blood-as-teacher/zray_bench/rows/forest_lru.zx) 及其真实生成 Zig 代码（`alloc_churn_mixed.zig` / `.abi.zig`）的逐行核查表明，此前拟议的 `take(x)` 关键字高估了语法层作用、偏离了真实根因：

1. **4 项高内存差距中有 3 项根本不需要写 `take`，真凶在底层表示与分配器接线**
    - `alloc_churn_mixed`（`s.ring[idx] = makeSlot(s.i)`）、`str_push`（`s.buf = []`）、`forest_lru_64x64`（`s.nodes[popped] = node`）以及 `map_insert_u64` 的状态字段本来就在 `loop` 中，编译器无需任何新语法就已经 100% 确知其独占性，且在 `s.ring[idx] = ...` 覆盖处**已经自动生成了 `if (cap != 0) zx.drop(...)`**。
    - `alloc_churn_mixed` 实测峰值内存仍高达 `468 MiB`（Blood `2.6 MiB`）的两个真实底层原因是：
        1. **嵌套切片进入结构体/数组/`Map` 时丢失了容量字段 `cap`**：`ChurnSlot` 存入 `ring` 时，内部 4 个数组字段全部被剥离容量退化为 16 字节只读切片 `[]const T`（`.view()`）；
        2. **子调用分配器绑错层级**：入口传入子函数 `makeSlot` 的仍是外层只涨不退的单调 `std.heap.ArenaAllocator`，对单调分配器调用 `free` / `drop` 是空操作，内存根本不会归还。
    - 这两处属于编译器底层值表示与分配器传递问题，加不加 `take(x)` 都必须修；修好之后无需任何新语法，内存即可回落至几 MB 级。

2. **在 zray 默认零拷贝共享语义下，“靠可选 `take(x)` 删掉编译器别名分析”不成立**
    - Rust 与 Blood 能在离开作用域时直接释放，前提是 `let b = a` 默认转移所有权（`a` 立即作废）。
    - zray 的核心契约是 `const b = a` 与 `{ xs: a }` 默认零拷贝共享（双方后续均可读取）。只要 `take` 是可选的，编译器就不能仅凭运行期 `cap != 0` 直接 `free`（否则会造成悬垂指针，而每次共享都清零 `cap` 又会导致无人释放而泄漏），因此依然省不掉存活与唯一性分析。

3. **`take(s.m.get(k))` 存在隐式副作用，而 zray 现成二元组方法已覆盖该场景**
    - `s.m.get(k)` 是纯读取表达式；若 `const cur = take(s.m.get(k))` 隔空删掉 `s.m` 中的键却不返回新 `Map`，直接违背 ZX“不隐式原地篡改原绑定”的值语义。
    - 实际上，ZX **现已内置**纯值二元组删除接口（`CollectionKind.MapDelete`，与 `const [next_free, popped] = s.free.pop()` 完全一致）：
        ```zx
        // 零新语法、零新保留字，现行语法与类型系统已原生支持：
        const [m1, cur] = s.m.delete(k)
        const next = (cur ?? []).push(val).value

        s.m = m1.set(k, next).value
        ```
    - 目前该写法未能零拷贝原地追加，仅仅是因为 `genz` 在 `Map` 条目存储和 `delete(k)` 返回第二元 `cur` 时未把独占容量 `val_cap` 原样移交出来。补上这一后端代码生成规则（并与 `BT-21` 单次哈希探测 `upsert` 合流），即可在不触碰前端语法、不改 30+ 份 IR 文件、不重编 `stage0` 的前提下生成与 Blood 完全等价的 `O(1)` 机器码。

---

## 2. 零新语法核心机制与生成的 Zig 代码

| 热点模式                                    | 用户 ZX 写法（零新语法）                                                       | `genz` 生成的普通 Zig（零运行库）                                                                                         |
| :------------------------------------------ | :----------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------ |
| 覆盖独占数组 / 状态中的嵌套聚合元素         | `s.ring[idx] = makeSlot(s.i)`                                                  | 嵌套独占缓冲保真容量（或经可回收 `zx.Arena` 精确归还）；子调用 `makeSlot` 绑定同一可回收分配器，覆盖前 `zx.drop` 真实回收 |
| 循环内重置独占缓冲                          | `s.buf = []`                                                                   | 在无逃逸与跨轮别名时直接降级为 `s.buf.len = 0`（保留 `cap` 原地复用）                                                     |
| 从独占 `Map` 拔出切片值原地追加后放回       | `const [m1, cur] = s.m.delete(k)` 后 `(cur ?? []).push(val).value` 再 `m1.set` | `O(1)` swap-remove 删除条目；若第二元 `cur` 被读取则将 `val_cap` 原样移交 `cur`（免拷贝原地 `push`），未读则 `zx.drop`    |
| 同键“读 → 改 → 回写”（协同 `BT-21`）        | 上述 `delete` + `set` 或 `BT-21` 统一 `upsert`                                 | 同一独占 `Map` 同键连续操作折叠为单次哈希探测就地更新槽位，省去二次探测与搬移                                             |
| 循环内短命容器（如每轮新建临时 `Map`/数组） | 自然局部声明 `const m0: Map<u64, u64> = Map.empty()`                           | 绑定循环级 `zx_iteration_arena` 每轮 `O(1)` 回卷，或离开作用域确定性 `zx.drop` 归还分级小块空闲链表                       |

- **体积与零运行时保证**：全程只生成普通静态 Zig 赋值、位掩码探测与按类型单态化的 `zx.drop`，无新运行库、无新语法节点、无泛型膨胀。
- **编译器减负保证**：不再在前端 `packages/compiler/src/zx/ownership/`（当前仅产出函数级粗标签）另起第 4 套位置状态机；同时将 `genz` 中为猜测释放安全而平行长出的 3 套遍历器统一收回 `uniqueness/` 既有单次索引事实。

---

## 3. 分步实施计划（`TK-0..4`，零新语法、免 `stage0`）

> 严格执行“先小范围试点验证、再动编译器”：`TK-0` 不改一行编译器代码，直接用手写降级 Zig 实测说话；任一指标不达标立即停下排查真实瓶颈。

### `TK-0`：手写生成 Zig 原型验证（Go / No-Go，不改编译器）

- 在 `tmp/blood-as-teacher-lab/take_proto/`（不提交）取 `nested_map_vec_mut`、`alloc_churn_mixed`、`str_push`、`forest_lru_64x64` 当前生成的 Zig，按 §2 手工接入：
    1. 子函数与主循环统一走可回收 `zx.Arena`（分级小块空闲链表 + 大块即时归还）而非外层单调 `ArenaAllocator`；
    2. `ChurnSlot` / `LruNode` 嵌套缓冲保留容量并由覆盖处 `zx.drop` 精确归还；
    3. `nested_map_vec_mut` 按 `Map.delete(k)` 移交 `val_cap`（及单次探测槽位原地更新）改写；
    4. `str_push` `s.buf = []` 降级为保留容量清零长度。
- 在空闲无并发构建环境下与 Blood 单独隔离对比，核对 64 位校验和 100% 一致。
- **Go 条件**：4 项全部满足耗时 `<= 1.06x` Blood、峰值内存 `<= 1.50x` Blood，且编译产物体积不高于改写前。
- **No-Go 条件**：任一项未过线即暂停进入 `TK-1`，把实测瓶颈写回本文档与待办清单。

### `TK-1`：嵌套值容量保真与可回收分配器全链路贯通（协同 `BT-17`）

- 修复独占容器（`T[]` / `Map<K, V>`）中聚合元素的嵌套切片被无条件剥离 `cap`（`.view()`）导致 `zx.drop` 无法精确归还或被迫靠 `@constCast` 猜长度的问题。
- 打通 `storageFree` 入口至内部辅助函数（如 `allocChurnMixed -> makeSlot`）的可回收 `zx.Arena` 分配器传递，消除子函数落回外层单调 `ArenaAllocator` 导致的 `drop` 空转。
- 保持 `CountingAllocator`、`FailingAllocator` OOM 注入与 `ZXC_RT_SCRUB=1` / `NOCACHE=1` / `GUARD=1` 全部契约全绿。

### `TK-2`：独占 `Map.delete(k)` 容量移交与单次探测原地更新（协同 `BT-21`）

- 在 `packages/genz/src/analysis/{map_runtime,tasks/parallel/execute/map,growth/declarations}/` 扩展现有 `CollectionKind.MapDelete` 降级：
    - 当目标 `Map` 独占且返回二元组的第二元（被移除旧值 `V?`）被后续表达式消费时，将条目保存的 `val_cap` 原样移交给返回的切片/容器值，使其后续 `.push` / `.with` 直接零拷贝原地复用；
    - 当第二元未被消费（如 `s.m.delete(k).value`）时，在 `O(1)` swap-remove 时自动对旧值调用 `zx.drop` 释放；
    - 当目标 `Map` 非独占（`cap == 0` 共享快照）时，保持写时复制与只读视图语义不变。
- 与 `BT-21` 协同：对同键紧邻的“取出/读取 → 修改 → `set` 回写”进一步折叠为单次哈希探测槽位就地更新，并视标准库易用性补齐零新语法的 `Map.upsert` / `Map.withCapacity`。

### `TK-3`：4 项基准隔离验收与 `zxc lint` 写法引导

- 在 `nested_map_vec_mut.zx` 中将 `copy(existing).push(val)` 改写为零新语法的 `const [m1, cur] = s.m.delete(k)`（或 `BT-21` `upsert`），其余 3 项（`alloc_churn_mixed.zx`、`str_push.zx`、`forest_lru.zx`）保持自然写法不变。
- 在空闲环境跑隔离基准并校验全部过线（§4）。
- 在 `packages/lint/src/semantic/`（`zxc` 单一事实源）新增 `copy-map-get-then-set` 性能提示：检测独占 `Map` 上“`copy(m.get(k))` 修改后立即 `m.set(k, ...)` 且旧引用不再使用”的模式，提示改用 `const [m1, cur] = m.delete(k)` 或 `upsert`，补齐正反例单测。

### `TK-4`：编译器减负——合并重复释放分析与共享运行时 AST 组合子（合并 `AR-32` + `AR-22`）

- **严禁新增平行遍历器**：将 `collections/update/drop_*`、`tasks/parallel/execute/map/owned_*` 与 `iteration/assignment/reset_alias.zx` 中重复手写的 3 套表达式全表扫描/字符串名污点分析，统一收敛到 `uniqueness/` 已有的单次索引所有权与别名事实上，物理删除重复遍历文件。
- **收敛运行时 AST 样板**：配合 `AR-22` 抽取 `mem_runtime` / `map_runtime` / `arena_runtime` / `growth` 中 15 组重名重复的本地 `ast/*.zx` 辅助为共享短组合子。
- **硬指标**：`TK-4` 净删除代码量 `>` `TK-1..3` 新增代码量，主编译器 `zxc-bootstrap` 体积与 `smoke_stage1.py` 冷编译耗时较动工前净下降（稳守 `<= 12.0s / <= 1200 MB` 红线）。

---

## 4. 量化验收标准

| 维度         | 达标线                                                                                                                               |
| :----------- | :----------------------------------------------------------------------------------------------------------------------------------- |
| 试点基准耗时 | `nested_map_vec_mut`、`alloc_churn_mixed`、`str_push`、`forest_lru_64x64` 全部 `<= 1.06x` Blood（空闲环境单独隔离测量）              |
| 试点基准内存 | 上述 4 项峰值内存全部 `<= 1.50x` Blood（如 `nested_map_vec_mut <= 11.1 MiB`、`alloc_churn_mixed <= 3.9 MiB`、`str_push <= 3.0 MiB`） |
| 正确性       | 校验和 100% 一致；所有权、集合与内存池测试在 Debug + `ZXC_RT_SCRUB=1` / `ZXC_RT_GUARD=1` / `FailingAllocator` 下零悬垂、零泄漏       |
| 产物体积     | 基准二进制体积不高于优化前（当前 `zray_fast` `713 KB` vs Blood `553 KB`）                                                            |
| 编译器自身   | 零新语法、免重编 `stage0`；完成后编译器自身代码净减少，`smoke_stage1.py` 冷编译 `<= 12.0s`、峰值内存 `<= 1200 MB` 且留足安全余量     |
| 架构红线     | 零运行库、零模板 / `RawCode`、四类越界写法零新增、零新增平行别名遍历器                                                               |
