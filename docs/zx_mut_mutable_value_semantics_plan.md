# ZX `mut` 无指针可变值语义与单一所有者统一 ABI 执行方案（`MVS-0..7`）

> **状态**：已确认并定稿表面语法（用户于 2026-12-24 拍板将表面关键字由初稿 `inout` 正式定为 **`mut`**，局部字典槽位初值复用原生 **`??`**，调用点采用**尺度 A：外层首次借出写 `mut`、函数内已声明 `mut` 的绑定继续透传可省 `mut`**；`MVS-0` 原型已验证 `GO`；已登记至 [todos_self_hosted.md](todos_self_hosted.md) `MVS-0..7`）
> **创建日期**：2026-12-24
> **核心定位**：在不引入裸指针、不引入生命周期标注 `'a`、不引入运行库或引用计数、不改变 RX 单向数据流的前提下，通过唯一新增语法 **`mut`（原地读写形参 + 局部容器/字段槽位投影）** 补齐 ZX 值语义的最后一块拼图，顺势统一单一所有者 24 字节容器布局与确定性释放，使编译产物的**运行耗时、峰值内存、二进制体积（含编译器自身体积）**三项天花板全面对齐 Blood / Rust。
> **内部命名全量统一说明**：按照用户后续明确要求，除表面关键字（`mut`）、字典槽位初值语法（`??`）、已声明 `mut` 绑定的透传省略规则（尺度 A）、`zxc format` 与诊断文案外，编译器内部文件名、目录名、AST/IR 节点与表列名也**同步全部统一为 `mut` 命名**（如 `is_mut`、`MutBind`、`MutRef`、`MutProject`、`MutWrite`、`mut_mask`、`mut_masks`、`mut_bind_symbols`、`mut_bind_values`、`zx/analysis/mut_check/` 等），全仓代码不再保留 `inout` 命名。`MVS-4` 晋升新 `stage0` 时，`dispatch.zx` 原 `const mut` 已提前更名为 `const mut_plan`，实现全仓零冲突启用。
> **理论与前置参考**：[Mutable Value Semantics (JOT 2022)](mutable_value_semantics.pdf) · [Blood as Teacher](blood_as_teacher.md) · [Blood 基准 Skill](../skills/blood-as-teacher/SKILL.md) · [ZX 设计文档](zx_design_doc.md) · [零新语法过渡前置 TK-0..4](zx_take_ownership_transfer_plan.md) · [根目录 SKILL.md](../SKILL.md)

---

## 1. 第一性原理诊断：为什么唯一该加的语法是 `mut`

### 1.1 实测暴露的三重共同瓶颈与 `MVS-0` 原型实证

zray 在纯计算与 SIMD 热路径上已多项反超 Blood，但在跨函数状态修改、长寿容器元素更替、产物体积与编译器自编译体积上曾撞上同一堵墙——ZX 原先只有 `loop` 内的 `s` 能原地改字段，跨辅助函数改状态必须打包返回 `{ state, rng, id }` 并生成 `val_*`/`viw_*` 双套结构体与 `.call`/`.callValue` 双入口转换胶水。

`MVS-0` 手写目标 Zig 原型在空闲环境与 Blood 同机隔离实测已全面验证 **GO**（校验和 100% 一致）：

- **`nested_map_vec_mut`**：**`2.851 ms`（`0.808x` Blood）/ `6.64 MiB`（`0.897x` Blood）**（单次哈希探测桶内直改 vs 原 `20.6 ms / 598 MiB` 及纯内存池版 `18.84 MiB`）；
- **`alloc_churn_mixed`**：**`8.497 ms`（`0.584x` Blood）/ `2.31 MiB`（`0.886x` Blood）**；
- **`str_push`**：**`0.428 ms`（`1.009x` Blood）/ `1.92 MiB`（`0.953x` Blood）**；
- **`forest_lru_64x64`**：**`7.576 ms`（`0.630x` Blood）/ `18.16 MiB`（`1.025x` Blood）**；
- **`ast_enum_fold` / `build_ast`**：**`2.460 ms`（`1.004x` Blood）/ `4.25 MiB`（`0.982x` Blood）**；
- **产物体积与符号数**：从现网 `zray_fast` **`713.5 KB`（`1,090` 个符号）** 降至 **`423.9 KB`（`753` 个符号）**，比 Blood（`553 KB`）还小 **23%**。

### 1.2 为什么只加 `mut` 一招就能顶掉 Blood 的三个语法（`mut` + `move` + `view T`）

zray 已有“参数默认只读借用”和显式 `copy(x)`，补上 `mut` 后即构成完整闭环（无需调用点 `move` 与类型层 `view T`）：

| 语义意图                         | zray 写法                                   | 编译期与机器码行为                                                                       |
| :------------------------------- | :------------------------------------------ | :--------------------------------------------------------------------------------------- |
| **只读借用**（85%–90% 常规传参） | `digestSlot(s.ring[idx])`（默认，零标注）   | 传 `*const T` 或切片视图，零拷贝、不转移所有权，调用后原绑定继续有效                     |
| **保留独立历史快照**             | `copy(x)`（已有）                           | 显式分配新存储，新旧互不影响                                                             |
| **所有权转入新容器 / 返回值**    | 直接写，只要后续不再读旧绑定（免写 `move`） | 末次使用自动 `O(1)` 移交 `24B { ptr, len, cap }`；若后续仍读旧绑定，报错提示写 `copy(x)` |
| **原地读写变量 / 字段 / 容器槽** | **`mut`（唯一新增语法）**                   | **单寄存器传 `*T` 位置原地读写；零包装返回结构体、零双套 ABI、零二次哈希探测**           |

---

## 2. 定稿语法与语义规范（`mut` + `??` + 尺度 A）

### 2.1 适用边界：RX 纯单向不变，ZX 仅在两处使用 `mut`

1. **RX（`.rx`）编排层完全不变**：RX 模块仍严格保持 `Input -> Output` 纯单向数据流与显式 `<State>` 边界；**禁止 RX `<Call>` 直接调用任何带 `mut` 形参的 ZX 函数**（编译期直接拦截报错 `E5`）。
2. **不允许随意声明普通局部可变标量（无 `const mut x = 1` / `let mut`）**：普通不可变绑定一律保持 `const`；`mut` 仅用于**函数原地读写形参**与**局部容器/字段槽位投影绑定**。
3. **ZX 函数 `mut` 形参与“尺度 A”调用规则**（同时支持文件内私有函数与跨文件纯 ZX 导出函数）：
    - **声明侧**：在参数名前写 `mut`；
    - **函数体内直接读写**：完全省略 `mut`，像 `loop` 中的 `s` 一样直接赋值、改字段或下标；
    - **调用点规则（尺度 A）**：
        - **外层首次借出必写 `mut`**：当把原本非 `mut` 身份的位置（如 `loop` 状态 `s.nodes`、独占局部容器或其字段/下标子路径）首次传给 `mut` 形参时，调用点**必须显式写 `mut`**，让外层读者一眼看清谁被原地修改；
        - **已声明 `mut` 的绑定继续透传可省 `mut`**：若实参根本身就是当前函数头已声明的 `mut` 形参（或当前块已声明的局部 `mut` 槽位绑定，含其字段/下标子路径），向子函数 `mut` 形参继续传递时**可直接省略 `mut`**（显式写出 `mut` 亦兼容放行），彻底消除多层连续透传 `ctx` 时逐行重复敲 `mut` 的噪音：
        ```zx
        function buildNode(mut nodes: AstNode[], mut rng: u64, budget: u64): u32 {
            rng = nextRng(rng)
            appendLeaf(nodes, rng)
            const id = integers.narrow(nodes.length)
            nodes = nodes.push(makeLeaf(rng, budget)).value

            return id
        }

        // 外层首次把循环状态借进去改：显式写一次 mut，一眼看清 s.nodes 和 s.rng 会变
        const left = buildNode(mut s.nodes, mut s.rng, 1)

        // 跨文件纯 ZX 辅助模块同样支持（内部连调 10 次 emit*(ctx, ...) 均无需重复写 mut ctx）：
        export function emitCall(mut ctx: AstState, callee: u32, args: u32[]): u32
        ```
4. **ZX 语句块内局部 `mut` 槽位投影绑定（字典初值复用原生 `??`，不使用 `default`）**：
    - **字典（`Map`）槽位单次哈希探测带初值投影**：直接复用 ZX 原生空合并运算符 **`??`**（与现有 `s.m.get(k)` 习惯完全一致，零新方法名、零 `default` 生词）：
        ```zx
        // 单次 SwissTable 哈希探测：命中 k 直接指向原桶内槽位，未命中以 ?? 右侧 [] 当场建槽
        mut bucket = s.m.get(k) ?? []
        bucket = bucket.push(val).value

        if ((s.i & 7) == 0) {
            bucket[0] = bucket[0] +% val
        }
        ```
    - **数组下标 / 结构体字段槽位单次定位投影**（位置本身已存在，无需 `??`）：
        ```zx
        mut node = s.nodes[slot]
        node.prev = lru_none
        node.next = old_head
        ```
    - **零重复集合方法**：`mut` 绑定在作用域内享有与现有 `loop` 状态 `s` 完全一致的赋值与更新规则（`x = ...`、`x.field = ...`、`x[i] = ...`、`+=`、`x = x.push(v).value`、`x = x.appendAssumeCapacity(v)`），不新增任何会隐式篡改普通 `const` 变量的 `void` 集合方法。

### 2.2 合法 `mut` 根位置与函数内独占律（Law of Exclusivity）

编译器仅在**当前函数内部**做线性局部检查（无需跨函数全程序猜测，且严禁任何 `fail-open` 步数截断）：

1. **合法的 `mut` 根（Rule E1）**：
    - `loop` 的 `next` 状态参数 `s` 及其字段/下标路径（首次借出需在调用点写 `mut`）；
    - 当前函数接收的 `mut` 形参及其字段/下标路径（继续透传可省 `mut`）；
    - 当前活跃的局部 `mut` 槽位绑定及其子路径（继续透传可省 `mut`）；
    - 当前函数内新建、无共享别名的独占局部容器绑定（首次借出需在调用点写 `mut`）。
    - **严禁**对只读输入 `in.*`、`useState`/`useSelector` 状态快照、模块级/导入 `const`、`walk` 只读帧或 `parallelMap` 捕获的外部绑定使用 `mut`。
2. **不相交独占律（Rule E3）**：
    - 在一次调用或一个局部 `mut` 绑定的活跃期（从绑定点到**最后一次使用点 NLL**）内，被借出的位置路径与同一语句/活跃期内的其他读写路径**必须静态不相交**。
    - 不同字段静态不相交：`step(mut s.nodes, mut s.rng, s.limit)` 与函数内透传 `step(nodes, rng, limit)` **合法**；
    - 同一根重叠路径：`step(mut s.nodes, s.nodes.length)` 或 `swap(mut a[i], mut a[j])` **直接报错**（提示先提只读局部常量 `const len = s.nodes.length`）。
    - `mut bucket = s.m.get(k) ?? []` 活跃期间，`s.m` 处于锁定状态，不得读写 `s.m`；在 `bucket` 最后一次使用后自动解锁，后续语句可继续正常访问 `s.m`。
3. **零逃逸约束（Rule E4）**：
    - `mut` 位置不是一等类型：不能写入结构体字段、数组元素、`Map`/`Set`、全局变量，不能作为函数返回值，不能被闭包捕获逃逸，也不能在 `Seq`/`Cursor` 生成器中跨 `yield` 暂停点持有。

### 2.3 编译器英文诊断契约（带源码行与 `^` 定位）

| 编号 | 触发场景                                         | 诊断核心文案                                                                                                                     |
| :--- | :----------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------- |
| `E1` | 对只读位置使用 `mut`                             | `cannot pass read-only <input / state snapshot / constant / captured binding> '...' as 'mut'`                                    |
| `E2` | 非 `mut` 根首次传入漏写 `mut`，或传给非 `mut` 参 | `parameter '...' is declared 'mut'; pass non-'mut' place '...' with explicit 'mut' at the call site`（反之提示移除多余 `'mut'`） |
| `E3` | 同调用或活跃期内重叠路径冲突                     | `overlapping access to '...' while borrowed as 'mut' at L:C; bind read-only values to a local constant first`                    |
| `E4` | 跨 `yield` 或闭包持有 `mut`                      | `'mut' projection '...' cannot live across a 'yield' suspension or closure capture`                                              |
| `E5` | RX `<Call>` 指向 `mut` 函数                      | `RX stage cannot call function '...' with 'mut' parameters; keep RX module boundaries pure value-in/value-out`                   |

---

## 3. 底层 ABI 与内存模型统一（同时压下内存与二进制体积）

### 3.1 `mut` 降级为普通 Zig（零运行库）

| ZX 源码                                           | 生成的普通 Zig                                                                                             |
| :------------------------------------------------ | :--------------------------------------------------------------------------------------------------------- |
| `function f(mut a: T, x: u64): u32`               | `fn f(allocator: std.mem.Allocator, a: *T, x: u64) !u32`（纯计算无分配时同步裁剪死 `allocator` 参数）      |
| 外层 `f(mut s.nodes, 1)` / 内层透传 `f(nodes, 1)` | `try f(allocator, &s.nodes, 1)` / `try f(allocator, nodes, 1)`（单寄存器传地址，零返回包装结构体）         |
| `mut bucket = s.m.get(k) ?? []`                   | `const bucket: *zx.Slice(u64) = try s.m.getOrPutDefaultPtr(allocator, k, .empty);`（单次 SwissTable 探测） |
| `bucket = bucket.push(val).value`                 | `bucket.* = try zx.pushExclusive(u64, allocator, bucket.*, val);`（桶内直改，零拷贝、零二次哈希）          |
| `mut node = s.nodes[slot]`                        | 单次边界检查后 `const node: *LruNode = &s.nodes.ptr[@intCast(slot)];`                                      |

### 3.2 收敛双套 `val_*` / `viw_*` 为单一所有者 24B 布局 + 确定性 `zx.drop`

1. **结构体 / 数组 / `Map` 内部统一保留 24B `{ ptr, len, cap }` 单一布局**：元素不再被剥离 `cap` 退化为 `[]const T` 只读视图，消除每个复合类型生成 `val_*` + `viw_*` 两套 Zig 结构体及 `.call` + `.callValue` 转换包装的体积膨胀。
2. **单一所有者确定性释放**：只读传参 `f(x)` 借用 `*const T`；值装入新容器、结构体或返回时在末次使用处 `O(1)` 转移 `24B` 所有权（后续仍读旧绑定时编译期提示 `copy(x)`）；独占槽位覆盖或独占局部离开作用域时当场对 `cap != 0` 子缓冲调用 `zx.drop` 归还分级小块池。

---

## 4. 分阶段执行路线（`MVS-0..7`）

- **`[x] MVS-0`（手写 Zig 降级原型三维验证，已完成 `GO`）**：5 项代表负载全部耗时 `<= 1.01x` Blood、峰值内存 `<= 1.03x` Blood，原型二进制由 `713.5 KB` 降至 `423.9 KB`。
- **`[ ] MVS-1`（前端 `mut` 语法、`??` 槽位投影、IR 表扩展、RX 边界守卫与格式化）**：注册表面关键字 `mut`，支持 ZX 同文件私有与跨文件纯 ZX 导出函数的 `mut name: Type` 形参、调用点 `mut place` 实参（及已声明 `mut` 绑定的省略透传）、语句块局部槽位投影 `mut bucket = s.m.get(k) ?? init` 与 `mut node = s.nodes[idx]` / `s.field`；全链路 AST/IR/文件名统一使用 `is_mut`/`Mut*`/`mut_*`（`core/{function,symbol,expression,control}_table` 等）；RX `<Call>` 拦截 `mut` 函数（`E5`）；打通 `zxc format` 幂等排版。
- **`[ ] MVS-2`（前端函数内独占律检查器与尺度 A 调用校验 `E1..E5`）**：校验合法独占根（`E1`）、尺度 A 调用匹配（`E2`：非 `mut` 根首次借出必写 `mut`，当前函数已声明 `mut` 的形参/槽位绑定及其子路径透传允许省略 `mut`）、活跃期 NLL 无重叠读写与容器锁定（`E3`）、禁跨 `yield`/闭包/返回值逃逸（`E4`），零 `fail-open` 截断，补齐正反例单测。
- **`[ ] MVS-3`（`genz` `*T` 单寄存器直降与 SwissTable `getOrPutDefaultPtr` 单次探测）**：`mut` 形参直降为 `*T`（外层传 `&place`、内层 `mut` 透传直传指针），`mut bucket = s.m.get(k) ?? init` 降级为 SwissTable 单次哈希探测返回桶内 `*V` 槽位指针。
- **`[ ] MVS-4`（三阶段自编译不动点与 `stage0` 晋升）**：清缓存完成 `stage0 -> stage1 -> stage2 -> stage3` 逐字节一致且 `smoke_stage1.py` `<= 12.0s / <= 1200 MB` 后晋升新 `stage0`（原 `dispatch.zx:177` 局部变量 `mut` 已更名为 `mut_plan`）。
- **`[ ] MVS-5`（单一所有者 24B 容器布局统一与双套 `val_*`/`viw_*` ABI 消减）**：结构体/数组/`Map` 嵌套容器统一保留 `24B { ptr, len, cap }`，贯通可回收 `zx.Arena`、末次使用所有权自动转移与覆盖/离域确定性 `zx.drop`，消减冗余 `viw_*` 与 `.call`/`.callValue` 转换胶水。
- **`[ ] MVS-6`（基准全面过线与 `genz` `AstState` 样板大瘦身）**：以自然 `mut` 写法（内部 `emit*(ctx, ...)` 免重复写 `mut`）验收 `nested_map_vec_mut`/`alloc_churn_mixed`/`map_insert_u64`/`str_push`/`forest_lru_64x64`/`interner_100k`/1BRC 等全部过线且产物体积对齐 Blood；将 `genz` 运行时 AST 构建器 `{ state: prev.state, id }` 迁为 `mut ctx: AstState` 短组合子，确保 `zxc-bootstrap` 体积与 `smoke_stage1.py` 耗时/RSS 显著净下降。
- **`[ ] MVS-7`（Lint 引导与全仓/官网 4 语种文档同步）**：新增跨辅助函数大结构体 `{ ...state, f: x }` 往返打包与 `copy(m.get(k))`+`m.set` 改写 `mut` 提示；同步更新 `docs/zx_design_doc.md`、根目录 `SKILL.md`、`rules/代码规范.md`、`docs/blood_as_teacher.md` 与官网 `en`/`zh`/`ja`/`ko` 文档及防漂移测试。
