# ZX `inout` 无指针可变值语义与单一所有者统一 ABI 执行方案（`MVS-0..7`）

> **状态**：已确认（用户于 2026-12-24 拍板作为语言唯一新增语法特性，已登记至 [todos_self_hosted.md](todos_self_hosted.md) `MVS-0..7`）
> **创建日期**：2026-12-24
> **核心定位**：在不引入裸指针、不引入生命周期标注 `'a`、不引入运行库或引用计数、不改变 RX 单向数据流的前提下，通过唯一新增语法 **`inout`（原地读写形参 + 局部容器/字段槽位投影）** 补齐 ZX 值语义的最后一块拼图，顺势统一单一所有者 24 字节容器布局与确定性释放，使编译产物的**运行耗时、峰值内存、二进制体积（含编译器自身体积）**三项天花板全面对齐 Blood / Rust。
> **理论与前置参考**：[Mutable Value Semantics (JOT 2022)](mutable_value_semantics.pdf) · [Blood as Teacher](blood_as_teacher.md) · [Blood 基准 Skill](../skills/blood-as-teacher/SKILL.md) · [ZX 设计文档](zx_design_doc.md) · [零新语法过渡前置 TK-0..4](zx_take_ownership_transfer_plan.md) · [根目录 SKILL.md](../SKILL.md)

---

## 1. 第一性原理诊断：为什么唯一该加的语法是 `inout`

### 1.1 实测暴露的三重共同瓶颈

当前 zray 在纯计算与 SIMD 热路径上已多项反超 Blood，但在跨函数状态修改、长寿容器元素更替、产物体积与编译器自编译体积上同时撞上同一堵墙：

| 维度             | 实测现状（zray vs Blood）                                                                                                                                 | 共同的底层根因                                                                                                                                                                                                                                                  |
| :--------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **产物体积**     | 41 项基准二进制：Blood **`553 KB`（`47` 个函数符号）** vs zray **`713 KB`（`1,090` 个函数符号）**；编译器自身涨至 **`15.47 MiB`**                         | ZX 只有 `loop` 内的 `s` 能原地改字段；跨辅助函数改状态必须打包返回 `{ state, rng, id }`，迫使每个复合类型生成 `val_*`/`viw_*` 两套结构体，每个模块生成 `.call`/`.callValue` 两套入口与转换胶水（`genz` 仅手拼 160 列 `AstState` 来回传参就膨胀至 ~`49,600` 行） |
| **运行时内存**   | `map_insert_u64` 曾达 `1,318 MiB`（Blood `2.3 MiB`）、`nested_map_vec_mut` `598 MiB`（Blood `7.4 MiB`）、`alloc_churn_mixed` `468 MiB`（Blood `2.6 MiB`） | 因无 `inout`，子函数改大结构体单字段只能写 `{ ...in, field: next }`（半共享半拥有），迫使嵌套在结构体/数组/`Map` 内的切片被抹去 `cap` 退化为只读视图并依赖单调 Arena 兜底；为猜测能否安全释放，`genz` 甚至长出 4 套平行遍历器（`48f / +7,768L`）仍难全过线      |
| **容器更新耗时** | `nested_map_vec_mut` `20.6 ms` vs `3.56 ms`（`5.8x`）、`interner_100k` `11.2 ms` vs `0.63 ms`、1BRC 单线程 `9.55x`                                        | 无法直接投影到 `Map` 桶内槽位原地修改；即便靠 `delete` + `set` 拔出再塞回也必须做两次哈希探测与槽位搬移                                                                                                                                                         |

### 1.2 为什么 `inout` 一招能顶掉 Blood 的三个语法（`mut` + `move` + `view T`）

Blood 为了实现零引用计数单所有权，在用户语法里同时引入了调用点 `mut`、调用点 `move` 与表面类型 `view T`。而在 zray 现有底座上，**只需补上 `inout` 一个关键字**，就能组成完整闭环：

| 语义意图                         | zray 写法                                   | 编译期与机器码行为                                                                       |
| :------------------------------- | :------------------------------------------ | :--------------------------------------------------------------------------------------- |
| **只读借用**（90% 常规传参）     | `digestSlot(s.ring[idx])`（默认，零标注）   | 传 `*const T` 或切片视图，零拷贝、不转移所有权，调用后原绑定继续有效                     |
| **保留独立历史快照**             | `copy(x)`（已有）                           | 显式分配新存储，新旧互不影响                                                             |
| **所有权转入新容器 / 返回值**    | 直接写，只要后续不再读旧绑定（免写 `move`） | 末次使用自动 `O(1)` 移交 `24B { ptr, len, cap }`；若后续仍读旧绑定，报错提示写 `copy(x)` |
| **原地读写变量 / 字段 / 容器槽** | **`inout`（唯一新增语法）**                 | **单寄存器传 `*T` 位置原地读写；零包装返回结构体、零双套 ABI、零二次哈希探测**           |

全仓命名冲突实测：`git grep -nw "inout" -- '*.zx' '*.rx'` 结果为 **`0` 处**，与现存全部代码 100% 零冲突。

---

## 2. 语言语法与语义规范

### 2.1 适用边界：RX 纯单向不变，ZX 开放两处 `inout`

1. **RX（`.rx`）编排层完全不变**：RX 模块仍严格保持 `Input -> Output` 纯单向数据流与显式 `<State>` 边界；**禁止 RX `<Call>` 直接调用任何带 `inout` 形参的 ZX 函数**（编译期直接拦截报错）。
2. **ZX 函数 `inout` 形参**（同时支持文件内私有函数与跨文件纯 ZX 导出函数）：
    - 声明侧在参数名前写 `inout`，调用点实参前**必须显式写 `inout`**（读写数据流在调用点一眼可见）：
        ```zx
        function buildNode(inout nodes: AstNode[], inout rng: u64, budget: u64): u32 {
            rng = nextRng(rng)
            const id = integers.narrow(nodes.length)
            nodes = nodes.push(makeLeaf(rng, budget)).value

            return id
        }

        // 调用点显式标出原地修改的位置，只读参数不标：
        const left = buildNode(inout s.nodes, inout s.rng, 1)
        ```
    - 跨文件纯 ZX 辅助模块（如 `genz` 的 AST 构造器）同样支持具名或默认导出函数带 `inout` 形参：
        ```zx
        export function emitCall(inout ctx: AstState, callee: u32, args: u32[]): u32
        ```
3. **ZX 语句块内局部 `inout` 槽位投影绑定**：
    - 用于对数组槽位、嵌套结构体路径或 `Map` 桶内条目做单次定位原地修改：
        ```zx
        // Map 槽位单次哈希探测投影（不存在时以 default 初值就地建槽，全程 1 次探测、0 拷贝）：
        inout bucket = s.m[k] default []
        bucket = bucket.push(val).value

        if ((s.i & 7) == 0) {
            bucket[0] = bucket[0] +% val
        }

        // 数组 / 嵌套结构体槽位单次边界检查投影：
        inout node = s.nodes[slot]
        node.prev = lru_none
        node.next = old_head
        ```
    - **零重复集合方法**：`inout` 绑定在作用域内享有与现有 `loop` 状态 `s` **完全一致**的赋值与更新规则（`x = ...`、`x.field = ...`、`x[i] = ...`、`+=`、`x = x.push(v).value`、`x = x.appendAssumeCapacity(v)`），不新增任何隐式篡改 `const` 变量的 `void` 集合方法。

### 2.2 合法 `inout` 根位置与函数内独占律（Law of Exclusivity）

编译器仅在**当前函数内部**做线性局部检查（无需跨函数全程序猜测，且禁止任何 `fail-open` 步数截断）：

1. **合法的 `inout` 根（Rule E1）**：
    - `loop` 的 `next` 状态参数 `s` 及其字段/下标路径（`s`、`s.nodes`、`s.ring[idx].nums`）；
    - 当前函数接收的 `inout` 形参及其字段/下标路径；
    - 当前活跃的局部 `inout` 槽位绑定及其子路径；
    - 当前函数内新建、无共享别名的独占局部绑定。
    - **严禁**对只读输入 `in.*`、`useState`/`useSelector` 状态快照、模块级/导入 `const`、`walk` 只读帧或 `parallelMap` 捕获的外部绑定使用 `inout`。
2. **不相交独占律（Rule E2）**：
    - 在一次调用或一个局部 `inout` 绑定的活跃期（从绑定点到**最后一次使用点 NLL**）内，被借出的位置路径与同一语句/活跃期内的其他读写路径**必须静态不相交**。
    - 不同字段静态不相交：`step(inout s.nodes, inout s.rng, s.limit)` **合法**；
    - 同一根重叠路径：`step(inout s.nodes, s.nodes.length)`（实参先求值除外？为保持极简确定性，同调用实参中出现同一路径重叠一律提示先提局部 `const len = s.nodes.length` 再调 `step(inout s.nodes, len)`）与 `swap(inout a[i], inout a[j])` **直接报错**（数组双下标交换走内建 `a.swap(i, j)` 或局部中转）。
    - `inout bucket = s.m[k] default []` 活跃期间，`s.m` 处于锁定状态，不得读写 `s.m`；在 `bucket` 最后一次使用后自动解锁，后续语句可继续正常访问 `s.m`。
3. **零逃逸约束（Rule E3）**：
    - `inout` 不是一等类型：不能写入结构体字段、数组元素、`Map`/`Set`、全局变量，不能作为函数返回值，不能被闭包捕获逃逸，也不能在 `Seq`/`Cursor` 生成器中跨 `yield` 暂停点持有。

### 2.3 编译器英文诊断契约（带源码行与 `^` 定位）

| 编号 | 触发场景                      | 诊断核心文案                                                                                                     |
| :--- | :---------------------------- | :--------------------------------------------------------------------------------------------------------------- |
| `E1` | 对只读位置使用 `inout`        | `cannot pass read-only <input / state snapshot / constant / captured binding> '...' as 'inout'`                  |
| `E2` | 调用点漏写或多写 `inout`      | `parameter '...' is declared 'inout' and must be passed with explicit 'inout' at the call site`                  |
| `E3` | 同调用或活跃期内重叠路径冲突  | `overlapping access to '...' while borrowed as 'inout' at L:C; bind read-only values to a local constant first`  |
| `E4` | 跨 `yield` 或闭包持有 `inout` | `'inout' projection '...' cannot live across a 'yield' suspension or closure capture`                            |
| `E5` | RX `<Call>` 指向 `inout` 函数 | `RX stage cannot call function '...' with 'inout' parameters; keep RX module boundaries pure value-in/value-out` |

---

## 3. 底层 ABI 与内存模型统一（如何同时压下内存与二进制体积）

### 3.1 `inout` 降级为普通 Zig（零运行库）

| ZX 源码                               | 生成的普通 Zig                                                                                             |
| :------------------------------------ | :--------------------------------------------------------------------------------------------------------- |
| `function f(inout a: T, x: u64): u32` | `fn f(allocator: std.mem.Allocator, a: *T, x: u64) !u32`（纯计算无分配时同步裁剪死 `allocator` 参数）      |
| `const r = f(inout s.nodes, 1)`       | `const r = try f(allocator, &s.nodes, 1);`（单寄存器传地址，零返回包装结构体）                             |
| `inout bucket = s.m[k] default []`    | `const bucket: *zx.Slice(u64) = try s.m.getOrPutDefaultPtr(allocator, k, .empty);`（单次 SwissTable 探测） |
| `bucket = bucket.push(val).value`     | `bucket.* = try zx.pushExclusive(u64, allocator, bucket.*, val);`（桶内直改，零拷贝、零二次哈希）          |
| `inout node = s.nodes[slot]`          | 单次边界检查后 `const node: *LruNode = &s.nodes.ptr[@intCast(slot)];`                                      |

### 3.2 收敛双套 `val_*` / `viw_*` 为单一所有者 24B 布局 + 确定性 `zx.drop`

引入 `inout` 后，跨函数局部字段更新不再依赖 `{ ...in, field: next }` 半共享混合结构体，编译器可分步完成底层大一统：

1. **结构体 / 数组 / `Map` 内部统一保留 24B `{ ptr, len, cap }` 单一布局**：
    - `ChurnSlot`、`LruNode`、`Map<string, u64[]>` 的元素不再被剥离 `cap` 退化为 `[]const T` 只读视图，彻底消除每个复合类型生成 `val_*` + `viw_*` 两套 Zig 结构体以及 `.call` + `.callValue` 转换包装的体积膨胀（直接把基准产物从 `1,090` 个符号压向 Blood 的几十个符号量级）。
2. **单一所有者确定性释放**：
    - 只读传参 `f(x)` 借用 `*const T`（小标量传值），不改变所有权；
    - 值装入新容器、结构体或返回时，在末次使用处 `O(1)` 转移 `24B` 所有权（源变量置空跳过析构；若源变量后续仍被读取，编译期直接提示使用 `copy(x)`，杜绝隐式多主人悬垂或无人释放泄漏）；
    - 任何独占槽位被新值覆盖（如 `s.ring[idx] = makeSlot(s.i)`）或独占局部变量离开词法作用域（如 `map_insert_u64` 每轮结束时的局部 `m`），当场对 `cap != 0` 的子缓冲执行静态单态化的 `zx.drop`，内存立即归还线程本地分级小块池（`32B..4096B` 空闲链表 + 大块双向链表直退）。

---

## 4. 分阶段执行路线（`MVS-0..7`，严格先试点后铺开）

> **铁律**：严守“先小范围试点实测、达标再动编译器”，以及“编译器能力提交与存量业务迁移提交严格分离（`AR-31`）”。

### `MVS-0`：手写 Zig 降级原型三维验证（Go / No-Go，零编译器改动）

- 在 `tmp/blood-as-teacher-lab/inout_proto/`（不提交）选取 5 个代表性负载：`nested_map_vec_mut`（`Map` 单次探测 `*V` 原地 `push`）、`alloc_churn_mixed`（统一 24B 嵌套切片 `ChurnSlot` + 可回收内存池确定性 `drop`）、`str_push`（独占缓冲 `len = 0` 复用）、`forest_lru_64x64`（`inout` 链表摘挂 + 淘汰 `drop`）、`build_ast`（`inout nodes, inout rng` 消除返回包装结构体）。
- 在空闲环境单独隔离测量耗时、峰值 RSS、函数符号数与二进制体积，并与同机 Blood 对比（校验和 100% 一致）。

> **实测结论（`MVS-0 = GO`）**：基于 `tmp/blood-as-teacher-lab/inout_proto/`（已删 `probe_*` 临时文件）在空闲环境下与同机 `blood_bench_bin` 单独 `/usr/bin/time -l` 隔离对比：
>
> | 负载                 |                 Blood |       `inout_proto_fast` | 比值（耗时 / RSS）  | 校验和                         |
> | :------------------- | --------------------: | -----------------------: | :-----------------: | :----------------------------- |
> | `nested_map_vec_mut` |   3.528 ms / 7.41 MiB |  **2.851 ms / 6.64 MiB** | **0.808x / 0.897x** | 一致（`11007074721065753643`） |
> | `alloc_churn_mixed`  |  14.551 ms / 2.61 MiB |  **8.497 ms / 2.31 MiB** | **0.584x / 0.886x** | 一致（`9191024116632253036`）  |
> | `str_push`           |   0.424 ms / 2.02 MiB |  **0.428 ms / 1.92 MiB** | **1.009x / 0.953x** | 一致（`203624`）               |
> | `forest_lru_64x64`   | 12.021 ms / 17.72 MiB | **7.576 ms / 18.16 MiB** | **0.630x / 1.025x** | 一致（`12251306639844429737`） |
> | `ast_enum_fold`      |   2.449 ms / 4.33 MiB |  **2.460 ms / 4.25 MiB** | **1.004x / 0.982x** | 一致（`8146892985291328775`）  |
>
> 二进制与符号规模：`inout_proto_fast` 为 **`434,064 B`（`423.9 KB` / `753` syms / `416` text funcs）**，较 `zray_fast` **`730,584 B`（`713.5 KB` / `1,090` syms / `616` text funcs）** 及 `blood_bench_bin`（`565,948 B` / `552.7 KB`）显著收敛，全面满足 `MVS-1` 启动条件。

- **Go 门槛**：5 项全部耗时 `<= 1.06x` Blood、峰值 RSS `<= 1.50x` Blood，且改写模块生成代码体积/符号数较现有双套 `val_*`/`viw_*` 显著下降。未达标即停止并修正设计，绝不盲目动编译器。

### `MVS-1`：前端语法、AST / IR 表扩展、`zxc format` 与保留字

- `packages/compiler/src/zx/frontend/lexer/` 与 `check_name.zx` / `resolve_params.zx`：注册关键字 `inout`（全仓现存源码 `0` 冲突）。
- `packages/compiler/src/zx/frontend/parser/`：
    - 函数形参支持 `inout name: Type`（覆盖同文件私有函数 `PrivateParameter.is_inout` 与纯 ZX 导出函数形参表）；
    - 调用实参支持 `inout place_expr`；
    - 语句块内支持局部槽位投影 `inout name = target[key_or_idx] [default init_expr]` 与 `inout name = target.field`。
- `packages/core/src/{function_table,symbol_table,expression_table,control_table}/`：以结构化位标记/节点编码 `inout` 形参位图与局部 `InoutBind` 控制语句，补齐编解码与所有枚举穷尽分支（严禁 `_ =>` 兜底）。
- `packages/lint/src/layout/`：支持 `inout` 形参、实参与局部绑定标准排版与幂等格式化；RX 分析层拦截 `<Call>` 调用含 `inout` 形参的函数（`E5`）。

### `MVS-2`：前端函数内独占律与生命周期检查器（`E1..E5`）

- 在 `packages/compiler/src/zx/` 建立纯函数内线性独占检查（不跨函数全程序猜测，无小深度 `fail-open` 截断）：
    - 校验 `inout` 根合法性（`E1`）与声明/调用点 `inout` 对称匹配（`E2`）；
    - 基于静态访问路径前缀树 + 末次使用点（NLL）校验活跃期内无重叠读写与所属容器重入（`E3`）；
    - 拦截跨生成器 `yield`、闭包捕获或返回值逃逸（`E4`）。
- 在 `packages/test/tests/ownership/` 补齐 `E1..E5` 全套正反例单测。

### `MVS-3`：`genz` `inout` 指针直降与 `Map.getOrPutDefaultPtr` 单次探测

- `packages/genz/src/analysis/` 将 `inout` 形参直接发射为 `*T` 指针参数，调用点发射 `&place`，赋值与 `.push`/`.with`/下标写直接作用于 `param.*`（彻底跳过返回包装结构体与 `callThread` 猜测）。
- `packages/genz/src/analysis/map_runtime/` 新增独占 SwissTable 单次哈希探测槽位指针原语（`getPtr` / `getOrPutDefaultPtr`），支撑 `inout bucket = s.m[k] default []` 零拷贝桶内原地更新；数组槽位投影降级为单次边界检查后的 `&slice.ptr[idx]`（联动 `bounds/` 静态免检）。

### `MVS-4`：三阶段自编译不动点与 `stage0` 晋升

- 清缓存执行 `stage0 -> stage1 -> stage2 -> stage3`，验证逐字节一致、冷编译 `smoke_stage1.py` `<= 12.0s / <= 1200 MB` 后晋升新 `stage0`，正式解锁标准库、基准与编译器自举源码使用 `inout`。

### `MVS-5`：单一所有者 24B 容器布局统一与双套 `val_*` / `viw_*` ABI 消减

- 依托 `inout` 接管局部字段更新，保留结构体、数组与 `Map` 嵌套元素的 `24B { ptr, len, cap }` 完整容量表示，打通子调用可回收 `zx.Arena` 分配器传递、末次使用所有权转移、覆盖点与离域点确定性 `zx.drop`（未在末次使用转移而后续仍读旧绑定时明确提示 `copy(x)`）。
- 按模块清理不再需要的 `viw_*` 镜像结构体与 `.call` / `.callValue` 双入口转换包装，压降生成 Zig 行数与最终二进制符号数。

### `MVS-6`：基准全面过线 + 编译器 `genz` `AstState` 大瘦身（合流 `AR-32` / `AR-22`）

- **基准过线**：以自然 `inout` 写法验证 `nested_map_vec_mut`、`alloc_churn_mixed`、`map_insert_u64`、`str_push`、`forest_lru_64x64`、`interner_100k`、1BRC 等全部满足耗时 `<= 1.06x` Blood、峰值内存 `<= 1.50x` Blood，且基准二进制体积向 Blood（`~550 KB`）收敛。
- **编译器自身减重**：
    1. 物理删除 `genz` 中因缺乏显式独占语义而临时堆出的 4 套平行释放/污点遍历器（`collections/update/drop_*`、`tasks/parallel/execute/map/owned_*`、`scope/bindings/reuse_*`、`iteration/assignment/reset_*` 共 `48f / ~7,768L`，合流 `AR-32`）；
    2. 将 `genz` 约 `49,600` 行运行时 AST 构建器中逐节点打包返回的 `{ state: prev.state, id }` 迁为共享 `inout ctx: AstState` 短组合子（合流 `AR-22`）。
- **硬指标**：`packages/genz` 代码总量、`zxc-bootstrap` 二进制体积与 `smoke_stage1.py` 冷编译耗时/峰值内存较 `MVS-1` 动工前**显著净下降**。

### `MVS-7`：Lint 引导与全量文档同步

- 在 `packages/lint/src/semantic/`（`zxc` 单一事实源）新增性能与可读性提示：检测大状态结构体跨私有函数 `{ ...state, field: x }` 往返打包及 `copy(m.get(k))` 修改后立即 `m.set(k, ...)`，引导改写为 `inout`。
- 同步更新 `docs/zx_design_doc.md`、根目录 `SKILL.md`、`rules/代码规范.md`、`docs/blood_as_teacher.md`（修订原 `P2` 表述为“无指针、默认只读借用，仅原地修改写 `inout`、保留双份快照写 `copy`”）及官网 `en`/`zh`/`ja`/`ko` 四语种文档，并纳入文档代码示例防漂移回归测试。

---

## 5. 并发轨道划分建议（实施前建独立 `plan-NNN.md`，严格互斥 `--owns`）

| 阶段       | 轨道 A                                                                                  | 轨道 B                                                                                | 轨道 C                                                                |
| :--------- | :-------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------ | :-------------------------------------------------------------------- |
| `MVS-1..2` | `packages/core/src/{function,symbol,expression,control}_table/` + `zx/frontend/`        | `packages/compiler/src/zx/{analysis,ownership}/` + `rx/analysis/`（`E1..E5` 检查）    | `packages/lint/src/layout/` + `packages/test/tests/ownership/inout_*` |
| `MVS-3`    | `packages/genz/src/analysis/{functions,expressions,statements}/`（`*T` 形参与调用直降） | `packages/genz/src/analysis/map_runtime/`（SwissTable `getOrPutDefaultPtr` 槽位投影） | `packages/test/tests/collections/` + `ZXC_RT_SCRUB`/`GUARD` 压力测试  |
| `MVS-5..6` | `packages/genz/src/analysis/{types,entry,growth}/`（24B 单一布局 + 删双套 `viw_*`）     | `packages/genz/src/analysis/{mem,map,arena}_runtime/`（`inout ctx: AstState` 瘦身）   | `skills/blood-as-teacher/zray_bench/` 与子系统基准隔离实测            |

---

## 6. 量化验收红线

1. **性能对齐**：目标基准套件与子系统耗时全部 `<= 1.06x` Blood（空闲环境单独隔离测量，校验和/SHA-256 100% 一致）。
2. **内存对齐**：全部高内存负载峰值 RSS `<= 1.50x` Blood（彻底消灭百 MB～GB 级滞留），Debug + `ZXC_RT_SCRUB=1` / `ZXC_RT_GUARD=1` / `FailingAllocator` 零悬垂、零越界、零泄漏。
3. **产物体积对齐**：消除双套 `val_*`/`viw_*` 与冗余包装返回结构体后，基准编译产物符号数大幅收敛、体积不膨胀并向 Blood 同级对齐。
4. **编译器自身减重**：`MVS-6` 完成后 `zxc-bootstrap` 二进制体积与 `smoke_stage1.py` 冷编译耗时、峰值 RSS 均低于动工前基线（严守 `<= 12.0s / <= 1200 MB`）。
5. **架构红线**：零运行库、零 `RawCode`/字符串模板、四类越界写法零新增、RX 编排层纯单向无副作用边界零破坏。
