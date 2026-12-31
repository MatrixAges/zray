# Blood 语言特性与架构全景（Feature Reference）

> **基线版本**：[anomalyco/blood](file:///Users/xwd/Documents/MatrixAges/blood)（`dev` 分支 commit `408777e`，语言快照 `v0.0.19`，MIT 协议）。
> **定位声明**：早期 pre-alpha 自举系统编程语言，面向原生机器码与 WebAssembly；1.0 前不承诺向后兼容，其密码学（`std.crypto`、`std.hash` BLAKE3、`pkg/bls`、`pkg/jwt`、`pkg/kzg`、`pkg/merkle`、`pkg/secp256k1`）与 TLS（`pkg/tls`、`pkg/tls/io`、`pkg/http/tls`）均未经独立审计，严禁用于生产环境。
> **zray 对比与借鉴蓝图**：见 [Blood as Teacher 借鉴分析与执行细节（`BT-1..29`）](blood_as_teacher.md)。

---

## 1. 概览与核心设计哲学

Blood 是一门用自身编写（自举）的系统级编程语言，编译至原生机器码（LLVM + 快速原生开发后端）和 WebAssembly。根据仓库实测清单 [repo-stats.json](file:///Users/xwd/Documents/MatrixAges/blood/bench/receipts/repo-stats.json)（截至 `ce1ab44`，2026-12-20）统计，主仓库包含 **4,646 个 `.blood` 文件**（其中 `compiler/` 1,640 个、`std/` 484 个），覆盖 **70 个官方包（`pkg/`）** 与 **35 个命令行/桌面应用（`apps/`，如 `bgrep`、`bfd`、`bjq`、`btoml`、`bdu`）**。

Blood 围绕五条核心信条构建：

1. **秒级增量闭环**：以“从修改代码到获得类型、所有权与受影响测试的完整裁决只需数秒”为首要工程目标，用代码库驱动的增量查询取代传统整文件重编。
2. **省去冗余，保留关键语义（Omit what context fixes, keep what tells the reader something）**：上下文能推导的类型、泛型实参、数字后缀与 `let mut` 一律省略；但 `mut`（可变借用）、`move`（所有权转移）、`.clone()`（深拷贝）、`?`（失败传播）和 `needs { ... }`（能力依赖）必须在源码与调用点显式可见。
3. **单一事实源与派生优先（State a fact once; derive the rest）**：能用 `@derive(...)` 或 `const` 表表达的逻辑绝不手写重复 `match`；一件事只在语言/CLI 中保留一种规范写法。
4. **安全与可信边界诚实**：用户 `.blood` 代码禁止 `unsafe` 块；仅 `std`、编译器与声明了 `ffi` 的本地包可接触 `std.Unsafe`；下载的第三方包默认零权限、零 FFI。
5. **以 Agent 评测驱动开发体验（Eval-gated DX）**：语法、诊断和格式化改动必须结合 AI 编程评测摩擦与编译器成本做取舍。

---

## 2. 语法、模块组织与类型系统

### 2.1 无 `import` 的命名空间与词法规范

- **文件归属与命名空间**：Blood 没有 `import` 语句。每个 `.blood` 文件属于一个包，通过 `namespace a.b` 声明当前命名空间（作用域持续到下一个 `namespace` 或文件末尾）。跨模块引用写点号全限定路径（如 `csv.parse`、`std.sys.Fs.read_text`，禁止使用 `::`）；`@prelude` 项（`Vec`、`Box`、`Option`、`Result`、`Map`、`Set`、`Ordering`、`NotFound`、`Eq`、`Copy`、`Storable`、`Shared`、`Mutex`、`Atomic`）可直接裸写。
- **标点与注释**：语句结尾省略分号（`;` 可解析但规范不写）；只允许 `//` 行注释与 `///` 文档注释，块注释 `/* ... */` 在词法/语法阶段直接拒绝。
- **可见性与伴生命名（`Owner.Companion`）**：
    - 导出项与导出结构体字段标 `pub`，隐藏项与私有字段标 `priv`（目标演进规则为裸声明即包内私有，配合 `@sealed` 标记封闭 trait/service）。
    - 同一包内同一限定名仅允许声明一次；同包同 `namespace` 的兄弟文件可直接按短名调用彼此的自由 `priv fn`，但 `priv fn Type.method` 仅限本文件可见。
    - 若结构体字段为 `priv` 或类型为 `linear`，其构造、更新、解构和 `mut` 借用被严格锁定在定义所在的“家”（同包、同精确命名空间且同信任域），外界无法构造或拆解，必须通过公开构造器与方法操作。
    - 属于某主类型的伴生类型/层/服务命名遵循 `Owner.Companion`（如 `Timebase.new`、`Particle.SoA.View`、`ApiTodos.App`）；首参数为 `T` 的 `T.f` 自动成为方法，支持 `.method()` 统一调用。

### 2.2 标量、值布局与 Zero-RC 内存表示

Blood 无 GC、无隐藏引用计数、无隐式 CoW：

| 类型                         | 64 位布局与语义                       | 说明                                                                                                                                                                                            |
| ---------------------------- | ------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `u8..u64`、`i8..i64`         | 固定位宽整数                          | **无 `usize`/`isize`**；索引与长度为 `u64`                                                                                                                                                      |
| `f16`、`f32`、`f64`、`bool`  | IEEE 浮点与布尔                       | 内置算术、位、比较直接内联支持                                                                                                                                                                  |
| `str`                        | 24 字节值类型，**<= 23 字节内联 SSO** | UTF-8 文本；`> 23` 字节堆上单所有权；`s[a..b]` 返回 `view str` 并检查 UTF-8 边界；支持 `"$x"` / `"${expr}"` 插值、原始串 `r#"..."#` 与 `"""` 缩进剥离块串；支持 `.push()` 就地追加，无 `+` 拼接 |
| `buf<T>` / `Vec<T>`          | 24 字节 `{ ptr, len, cap }`           | 静态切片（`cap == 0`）与借用切片不原地释放；64 位 `CAP_LIMIT` 限制 `< 2^48`，利用高位做 niche 优化                                                                                              |
| `Box<T>`                     | 8 字节堆指针                          | 单一所有者堆盒：`Box.new`、`.get()`、`.view()`、`.set()`、`.take()`                                                                                                                             |
| `[T; N]` / `[T]`             | 定长数组 / 借用切片                   | `b"AB\x00"` 为 `[u8; 3]`；`[T; N]`、`Vec<T>`、`str`、`std.bytes.Bytes` 自动借用为 `[T]`/`[u8]`；`mut [T; N]` 自动退化为 `mut [T]`                                                               |
| `Option<T>` / `Result<T, E>` | 可空与结果枚举                        | 构造支持点前缀简写 `.Some(x)`、`.None`、`.Ok(v)`、`.Err(e)`（规则 P/P'：单字段具名变体自动按位置 0 构造与匹配）                                                                                 |
| 递归 `enum`                  | 无头节点（headerless）、单所有权      | 深拷贝 `.clone()` 采用**无栈遍历（stackless）**，避免深层递归爆栈                                                                                                                               |
| `(A, B)` / `view T`          | 元组与显式只读视图类型                | 元组 `.0`/`.1` 访问；`view str`、`Vec<view T>` 用于在结构与容器中持久保存借用                                                                                                                   |

### 2.3 数值转换、溢出默认检查与精化/契约

- **无 `as` 强转**：所有数值类型转换统一用显式方法（`x.to_u64()`、`x.to_i32()`、`x.to_f64()`、`x.to_i32_sat()` 等），其中整数转整数保留低位、按源符号扩展且不 trap，浮点转整数向零截断并饱和（NaN 得 `0`）。
- **受限隐式拓宽**：仅在**无符号整数比较**（`== != < <= > >=`）以及**无符号右移/左移计数**中自动将较窄无符号数零扩展对齐（如 `i: u32` 与 `x: u64` 的 `i < x` 和 `x >> i`）；算术、按位 `&/^/|/` 与有符号数绝不隐式拓宽。
- **默认溢出检查（Dev 与 Release 均开启）**：`+`、`-`、`*`、一元 `-`、`/0`、`MIN / -1` 以及移位越界在 Debug 和 Release 下默认全部检查并 trap；按函数标记 `@overflow(wrap)` 可开启回绕算术与移位计数掩码（除法/取余仍检查），或局部调用 `wrapping_add` / `checked_add`。
- **精化类型（`where`）与运行时契约（`requires` / `ensures`）**：
    - `type Percent = u64 where self <= 100`：无符号常量或路径守卫已证明时免检查，否则 `Percent(n)` 运行时 trap，`Percent.check(n)` 返回 `Option<Percent>`。
    - 自由函数支持 `requires cond` 与 `ensures { r => cond }`（`requires` 违约归咎调用方 `RequiresViolation`，`ensures` 违约归咎被调方 `EnsuresViolation`）。虽然是**运行时检查而非静态形式证明**，但它们同时喂给编译期边界证明器（`compiler/prove`）与 LLVM，用于消除函数体内冗余检查。

### 2.4 控制流、模式匹配、泛型与二等闭包

```rust
fn sum_to(n: u64) -> u64 {
    loop (i: u64 = 0, acc: u64 = 0) {
        if i > n { break acc }
        continue(i + 1, acc + i)
    }
}

let names = [entry.name.clone() for entry in entries if entry.ok]
```

- **表达式化控制流**：`if`、`match`、`loop` 与 `for ... else` 均为表达式。状态循环 `loop (i: u64 = 0, ...) { ... continue(...) }` 每条路径必须显式 `continue(...)` 或 `break`/`return`；`for` 支持 `for x in xs`（只读借用）、`for x in mut xs`（原地修改元素）、`for x in move xs`（消费 `Vec`）。
- **流敏感模式测试**：`if x is .Some(v) && v > 0 { ... }`、`while step() is .Some(v) { ... }`、`let .Some(v) = x else { return }`、`k is .A | .B`；`match` 强制穷尽，支持纯只读守卫 `pat if cond => ...`（守卫内禁止写/move/`defer`/`fail`/`needs`）。
- **泛型与约束边界**：
    - 单态化静态泛型；函数/`impl`/`trait` 上的裸 `<T>` 默认要求 `Discard`，线性类型需写 `<T: ?Discard>`；而 `struct`/`enum` 类型头无隐式 `Discard`（可直接放 `Option<std.os.Fd>`），需要时写 `<T: Discard>`。
    - **结构化标记 Trait 自动判定**：`std.Copy`、`std.Clone`、`std.Discard`、`std.Storable`、`std.Portable`、`std.Shareable` 由编译器根据字段结构自动决定，禁止显式 `impl` 这些 trait 或把 `Clone` 写进 `@derive`。
    - **运算符约束与孤儿/覆盖规则**：只有 `std.Eq`（`==`/`!=`）和 `std.Ord`（`< <= > >=`）可重载，算术运算符不可重载；禁止孤儿 `impl`、重叠 `impl` 与无头万能 `impl<T> Trait for T`（`blanket_impl`）。
- **二等内联花括号闭包（Second-class closures）**：
    - 采用 `{ x => body }` 与尾随闭包写法（`xs.filter { x => x.ok }`、零参 `retry() { ... }` / `{ => ... }`），闭包类型记为 `A -> B`（右结合，可选 `from { ... } fails E`）。
    - 捕获型闭包**不能存入局部变量或结构体字段**（触发 `second_class_closure`），仅允许在调用点直接传递并单态化展开，支持将外层回调参数借用转发给内层（如 `sort_by(cmp)?`），并支持透传 `fails E`。
- **类型孔洞（Typed holes）**：支持 `?N: Type` / `$name` 占位，编译器报错输出预期类型与作用域内可用局部变量，便于人机渐进式补全代码。

---

## 3. 无生命周期注解的 Zero-RC 所有权模型

Blood 选择了与 Rust 类似“单写者或多读者、单一所有者”的内存安全路径，但**完全取消了显式生命周期参数（`'a`）**。其完整语义由 [ownership-spec.md](file:///Users/xwd/Documents/MatrixAges/blood/docs/features/ownership-spec.md) 的 16 条规则定义（已落地规则 1–14 与 16；规则 15 存储捕获闭包暂未实现）。

### 3.1 编译器如何摆脱 `'a` 生命周期语法？

Blood 将**局部位置（place）和跨函数摘要（function summary）**作为一等分析单元：

- **调用模式三态**：`let x = ...` 默认可变（禁用 `let mut`）；函数形参默认为只读借用，写或转移分别声明 `mut x: T` 与 `move x: T`，且**在调用点必须重复标出 `mut`/`move`**（点调用接收者自动补 `mut`，如 `v.push(x)`）。
- **Origin（来源集合）推导与可选标注**：编译器为每个函数自动推导其返回值可能指向的输入来源（origins）与可能修改的字段集合；必要时可在签名写 `-> view str from { a, b }` 限定上限。由于调用方依据精确的函数摘要校验，修改被调函数体可能使调用方失效并触发同轮增量复检。

### 3.2 超越传统 Rust 借用检查的亮点规则

| 规则编号        | 机制                          | 与传统借用检查相比的差异                                                                                                                  |
| --------------- | ----------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| **规则 3 / 16** | **NLL 末次使用释放**          | 租借（`let w = v[0]`）在持有者最后一次使用后立即结束，之后即可对 `v` 写入或扩容。                                                         |
| **规则 4 / 5**  | **跨 `mut` 调用的字段级隔离** | 持有 `g.name` 的视图时，`advance(mut g)` 若摘要只写 `g.score`，`g.name` 视图在调用后依然有效；只有 `rename(mut g)` 才会触发 `live_view`。 |
| **规则 6**      | **元素级位置与原地写**        | `rows[i].n = 5` 直接原地写入；而 `let r = rows[i]` 创建局部视图（改 `r.n` 只改副本）。                                                    |
| **规则 7**      | **首参 `mut` 的左到右求值**   | `v.push(v.len())` 与 `v.push(wipe(mut v))` 合法：实参先求值，最后才对第 0 个 `mut` 接收者加写锁。                                         |
| **规则 8**      | **语句间临时置空 `mut` 位置** | 允许先 `move` 出 `p.a` 再赋回新值，**无需 `mem::replace` 仪式**，只需保证每条退出路径不留空（否则报 `mut_place_empty`）。                 |
| **规则 11**     | **Polonius 式分支返回借用**   | 允许在一分支提前 `return` 视图、在另一分支 `push` 修改容器（如 `first_or_add`）。                                                         |
| **规则 12**     | **词法作用域 Arena 防逃逸**   | `provide { std.mem.Arena } { ... }` 内分配的切片严禁通过 `return`、外层赋值或循环控制流逃逸出块（`region_escape_return`）。               |

### 3.3 线性类型（`linear`）、`defer`/`errdefer` 与线程本地分配器

- **`linear struct` / `linear enum`**：必须被显式消费恰好一次（`Fd`、`DirFd`、`Shared<T>`、`Task<T, E>`、`Channel<T>`、`kv.KvDb`），且构造与解构受包/命名空间封存保护。配合 `std.mem.take` / `replace`、`Vec.replace` / `take`、`Vec.new_linear<T>()` 与 `drain_with` 管理非 `Discard` 资源。
- **`defer` 与 `errdefer`**：在顺序退出、`return`、`?`、`fail`、`break`、`continue` 时严格逆序执行（trap 不触发）；禁止从 `defer` 中跳转或用 `?` 早退（`jump_out_of_defer`）。
- **线程本地分配器与三调试开关**：每个线程维护 `<= 4 KiB` 空闲链表（每线程上限 ~202 KiB）和 32B/64B 16 KiB slab（突发后保留峰值的 1/4，限 4–64 MiB，线程退出全量归还）。提供三项运行时排错环境变量：
    - `BLOOD_RT_SCRUB=1`：释放时用 `0xDD` 填充并在复用前校验；
    - `BLOOD_RT_NOCACHE=1`：绕过缓存直通系统分配器（配合 ASan / `leaks`）；
    - `BLOOD_RT_GUARD=1`：紧邻分配块放置保护页。

---

## 4. 静态效应、服务注入、错误模型与供应链权限沙箱

### 4.1 代数效应风格的编译期依赖注入（`needs` / `service` / `layer` / `provide`）

```rust
fn page_size() -> u64 needs { std.sys.Fs } {
    let text = std.sys.Fs.read_text("page_size.txt") ?? ""
    std.num.parse_u64(text.trim()) ?? 25
}

test "read the page size from a file" {
    provide { std.sys.MemFs } {
        std.sys.write_text("page_size.txt", "50\n")?
        assert page_size() == 50
    }
}
```

- **显式效应行**：`fn f(x: T) -> U needs { S } fails { E }`，返回值在前，`needs` 与 `fails` 在后；辅助函数不得在函数体内擅自 `provide` 宿主服务（报 `service_wiring`），必须向调用方声明 `needs`，由入口 `main` 或 `test` 根部统一注入。
- **有状态层与中间件叠加**：
    - `layer S.Impl(params): S fails { ... } { let ...; defer ...; errdefer ... }` 在 `provide` 作用域帧上按顺序求值并在退出时 LIFO 析构；支持 `..` 转发未重写的服务操作（`layer S.Wrap: S needs { S }`），多个同服务包装层按从左到右顺序自动叠在基础层之上，无需嵌套 `provide`。
    - `service S default L` 为 `main` 提供默认层（如 `std.sys.*` 的 15 项宿主服务）；`bundle B = { ... }` 将多个服务/层打包复用；`provide { std.sys.Host }` 按实际用到的无状态服务惰性计费。

### 4.2 静态类型化失败通道（`fails` / `?` / `??` / `try..catch`）

- 支持 `fail .NotFound` 上下文推断、用 `?` 同时传播 `fails` / `Option` / `Result`、用 `??` 提供默认值、用 `try expr` 把单错误转为 `Result<T, E>`。
- `try { ... } catch { ... }` 要求**穷尽覆盖**所有可能失败或以 `_ => ?` / `_ => v` 兜底；支持用 `|` 跨错误类型合并匹配臂；静态拒绝不可达分支（`unreachable_catch_arm`）并由 lint 警告吞掉错误的 `SilentCatch` / `EmptyCatchSwallow`。

### 4.3 包管理与供应链能力沙箱（`package.blood`）

Blood 在包清单层实施了极为严格的**最小权限（Object-Capability）与供应链防投毒模型**：

1. **外部依赖默认零权限**：第三方依赖默认拿不到任何宿主能力（`caps: []`）且不能运行 C 代码或回调。
2. **显式授权与传递链审计**：直接依赖通过 `Dep { name, caps: [...], allow_ffi, allow_callbacks }` 授权；**间接依赖（依赖的依赖）无权自行声明权限**，必须由根项目清单通过 `Grant { via: ["http", "tls"], caps: [.Fs] }` 逐跳放行（十种细粒度能力：`.Fs`、`.Net`、`.Process`、`.Env`、`.Stdio`、`.Tty`、`.Clock`、`.Random`、`.Db`、`.Scheduler`）。
3. **锁文件校验与调试宏禁令**：`package.lock` 锁定内容哈希，一旦 `.blood/pkgs/` 内文件被篡改或缺失即拒绝加载；外部依赖中禁止保留 `dbg()` 或 `std.dbg`（报错 `dbg_in_external`），Release 构建也会自动剥离 `dbg()` 的输出与 `Show` 开销。

---

## 5. 结构化并发与确定性仿真

所有并发原语挂靠在 `std.tasks.Tasks` 服务之下：生产环境提供 `std.tasks.PoolTasks`（工作窃取线程池），测试环境提供 `std.tasks.Tasks.Deterministic`（协作式纤程调度器）+ `std.tasks.SimClock`（虚拟时钟）。

- **结构化并发原语**：
    - `scope { ... }` / `scope(max_concurrency = N) { ... }`：保证子任务在离开作用域前全部 join 结束。
    - `fork { expr }` 返回线性句柄 `Task<T, E>`，必须消费（`join`、`join_ok` 或 `cancel`）。
    - 组合原语：`all { a, b }`（任一失败即取消并等待兄弟任务）、`race { a, b }`（取最快完成或失败者并取消其余）、`race_ok { a, b }`（取首个成功者）、`with_timeout(duration) { ... }`（超时取消并失败 `std.tasks.Timeout`）。
- **数据并行**：`par_map`、`par_for`、`par_map_dynamic`（工作窃取分块）与 `par_for_chunks_mut`（互斥可变切片分块），由编译器检查跨线程捕获对象满足 `Portable` / `Shareable`。
- **零堆锁与同步原语**：`std.sync.Mutex<T>` 是**内联线性零堆锁**（通过 `m.with { mut v => ... }` 作用域加锁，失败自动解锁，重入或毒化 trap）；另有 `Atomic<T>`、`CachePadded<T>`（或 `@align(128)`）、线性原子引用计数 `Shared<T>`、线性 MPMC 有界/无界 `Channel<T>` 与 `Sink<T>`，以及无 fd 信号原语 `WaitFlag`。

---

## 6. 编译期元编程、纯血 `@deriver` 与内置派生生态

Blood 不提供 C 宏或任意类型反射，而是采用**受控、纯函数、有预算上限的编译期派生器（`@deriver`）**：

- **机制（`std.meta`）**：Trait 作者用 `@deriver(fn_name, attrs: AttrStruct, uses: [...])` 指定纯函数 `fn(Schema) -> DerivePlan`。`Schema` 和 `Builder` 采用扁平句柄表（`Def`、`Ty`、`Pat`、`Expr`）防止伪造符号哈希；支持 `quote { ... }` 语法构造 AST，生成结果再走与手写代码完全相同的类型与所有权检查。
- **确定性双引擎与预算**：`@deriver` 默认限制在 `50M` 步 / `1M` 次分配 / `64 MiB` 存储之内，支持在 BIR 解释器与缓存原生动态库两种模式下执行，并可通过 `BLOOD_COMPTIME_DIFF=1` 做双引擎一致性差分校验。
- **开箱即用的高杠杆 `@derive` 生态**：
    - 基础与布局：`Copy`、`Eq`、`Ord`、`Hash`、`Show`、`Default`、`std.SoA`（自动生成列式存储 `{T}.SoA`、`.View`、`.Ref`、`.Iter`）、`std.Draw`（用于基于 `Tape` 的结构化随机生成）。
    - 协议与全栈生成：`std.Json`、`bind.Pack`（二进制编解码，支持规范 unsigned varint 与 ZigZag）、`cli.Command`（生成命令行解析/补全/帮助）、`http.Api`（从一份 `service` 定义同时生成路由器 `Routes`、强类型 `Client` 与内存 `Loopback` 测试端）、`sql.Row`/`sql.Table`/`sql.Params`、`abi.C`/`abi.Metal`（生成 C11 头文件声明与 Metal 着色器 ABI）、`verify.Statechart`（生成 Mermaid 状态图）。

---

## 7. 形式化验证、测试框架与静态边界证明

Blood 将静态防错与动态探索紧密结合为三大支柱：

### 7.1 纯 Blood、零 SMT 静态边界证明器（`compiler/prove`）

- 参见 [compiler/prove/README.md](file:///Users/xwd/Documents/MatrixAges/blood/compiler/prove/README.md)：**确定性区间/差分约束抽象解释器 + 所有权/SSA 校验器**，完全不使用外部 SMT 求解器（Z3 仅限离线开发期对转换函数做差分健全性测试），编译期确定且快速。
- **双模式架构**：规划阶段用 `Mode.Infer` 消除可证明安全的数组越界、算术溢出、除零与移位检查；直接代码发射阶段要求持有 `VerifiedUnit` 令牌并在 `Mode.Check` 下重新校验所有已宣称的 `Proved`/`NoWrap`/`NonZero` 标记，**绝不信任未经校验的缓存声明**，且没有 `--no-prove` 或 `assume` 后门。
- **零搜索证书回放核（`compiler/prove/witness.blood`）**：以纯 Blood 无搜索、无递归、零堆分配方式重放差分路径与负环证书。

### 7.2 一体化验证库 `pkg/verify`

参见 [pkg/verify/README.md](file:///Users/xwd/Documents/MatrixAges/blood/pkg/verify/README.md)，基于统一的 `std.Tape` 字节选择带、`ShrinkCursor`（ShortLex 启发式缩减）与 `bt1_` 重放令牌构建：

- **基于属性与差分测试**：`verify.property` 与 `verify.compare`（快实现 vs 参考实现差分对拍），支持一键生成 `--replay bt1_...` 复现失败用例。
- **有限状态模型检测（TLA+ 风格）**：定义 `Model<S, A>`（`init`、`actions`、`step`、`check`，缓冲区复用达零分配），支持 `Spec.explore`（BFS 全状态空间探索）、`Symmetric<S>` 对称约简、`liveness`（Tarjan SCC 检验弱/强公平性下的 `<>P`、`[]<>P`、`<>[]P`、`P ~> Q`）、`conform` / `refine` / `refine_out`（具体实现与抽象规范的步进精化校验）、Wing–Gong + Lowe 记忆化的 `linearizable` 并发线性一致性检验。
- **无状态并发探索（`conc.blood`）**：支持 DFS 与带睡眠集的 DPOR 动态偏序约简，以及显式弱内存模型（`WeakMem`）探索与调度抢占缩减。
- **Antithesis 风格覆盖导向与变异门禁**：`ReachTracker`（`always`/`sometimes`/`reachable`/`maximize`）+ `SwarmMask`（最多 64 位 Swarm 测试掩码）+ `verify.breaks`（先失败变异测试门禁，保证验证测试能真正抓出植入 Bug）。

### 7.3 内置测试替身与 `@budget` 性能红线

- **内置可替换测试层**：`std.sys.MemFs`（内存文件系统）、`Clock.Test` / `Clock.Fixed`、`Env.Test`、`Stdio.Capture` / `Null` / `BrokenPipe` / `Full`、`Random.Fixed`、`std.sim.NetEnv`（内存网络）、`http.Call.Loopback` 与线性临时目录 `std.r#test.TempDir`。
- **`@budget(max_steps, max_heap_allocs, max_buffer_copies)`**：可在测试包装函数上声明 `@budget(max_heap_allocs: 0)` 或 `@budget(max_buffer_copies: 0)`，运行时借助线程局部计数器的保存/恢复栈帧在违背零分配或零拷贝的精确动作点直接 trap（注意避免直接标在跨单元热叶函数上以免阻断内联）。

---

## 8. 编译器架构、增量代码库与多后端流水线

Blood 抛弃了传统“每次从磁盘文本重头解析文件”的编译管线，采用以内容寻址代码库（`store_v2`）与细粒度查询引擎（`query`）为中心的架构：

```mermaid
flowchart LR
    Src["磁盘 .blood 源码 / package.blood"] -->|"blood load / 自动同步"| Store["store_v2 (Merkle Radix Forest + WAL + 预编译 std-store)"]
    Store -->|"定义级内容哈希"| Query["query 增量引擎 (签名与函数体分离缓存)"]
    Query -->|"Mode.Infer + Mode.Check"| Prove["compiler/prove (纯 Blood 静态边界与所有权证明)"]
    Prove -->|"TestTier 五级纯度判定"| VM["BIR VM 解释器 (comptime / --trace / --fuzz / Pure 测试缓存)"]
    Prove -->|"快速增量开发 (--dev)"| Dev["原生 Dev 后端 (dev_arm64 Mach-O JIT / dev_x64 ELF)"]
    Prove -->|"优化发布与跨平台"| LLVM["LLVM 后端 (20 目标: 原生 / Wasm32 / iOS / Android)"]
```

- **`store_v2`（内容寻址森林 + WAL）**：按定义粒度（`DefId`）存储源码/索引，附带预编译的只读标准库快照 `std-store/sysroot.k2`（启动项目无需重编 `std`）。
- **`query` 与 5 级 `TestTier` 自动分级（[test_schema.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/query/close/test_schema.blood)）**：
    - `Pure`（无能力、无目标平台读取）：在 BIR VM 跑一次，跨所有主机与目标缓存裁决（`blood test` 自动跳过未受影响测试）；
    - `TargetPure`（读取 `size_of` / `std.os.target()` 等）：按目标平台缓存；
    - `Sandboxed`（仅用 `ambient_caps == 0` 的内存层如 `MemFs`）：进程内确定性沙箱运行；
    - `HostEffectful` / VM 不可跑用例：直接走原生测试且不固化缓存。
- **三路执行与双原生后端（非测试源码合计 301 文件 / 173,167 行，共用 `compiler/codegen` 17f / 10,655L 唯一 `TypeLayout` 与 `FnAbi` 决策表）**：
    - **BIR VM**：驱动 `--trace`（故障时打印栈帧与最近 256 条事件及局部变量值）、`--fuzz`、编译期求值与纯测试；
    - **自研快速开发后端（`asm` 23f / 12,300L + `dev`/`dev_arm64`/`dev_x64` 38f / 12,093L）**：单趟将 BIR 降级为 ARM64 / x86-64 机器码并写出 `MH_OBJECT` / `ELF64` `.o`；开发态直接输出预留 `.text` 尾部扩容区与间接分发表的 `MH_EXECUTE` / `ELF` 可执行映像及内存 JIT，配合 137 行纯 Blood 页级 SHA-256 苹果 Ad-hoc 签名器（[codesig.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/dev_arm64/codesig.blood)，未写全零 4 KiB 页直填 `ZERO_PAGE_SHA256` 常量免算哈希），支持改单函数后原地覆写槽位并仅重签脏页的毫秒级增量热补丁（[incremental.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/dev_arm64/incremental.blood)），遇未覆盖指令经结构化 `NativeGap` 显式回退并通过三路差分 Oracle 对拍；
    - **LLVM 后端（`llvm` 89f / 57,156L + `emit` 104f / 56,677L + `link` 30f / 14,286L）**：支持 20 个官方目标（macOS arm64/x64、Linux x64/arm64 gnu & musl、实验性 Windows、Android API 28+、WebAssembly `wasm32-unknown-unknown`/`wasm32-wasip1`、iOS/tvOS/visionOS/watchOS 静态库），支持 `--emit exe|cdylib|staticlib|dylib|ir`、`--emit-header`（生成带 `blood_thread_enter`/`blood_last_trap_code` 的 C 头文件）以及搭配 `--state-type` 的原生热重载 `dylib`；其进程内编译驱动 [libllvm.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/libllvm.blood)（~900L）不静态链接 LLVM，而在编译期按需动态加载宿主 `libLLVM 18+`，按每线程独立 `LLVMContext` + 7 档 `LLVMTargetMachine`（含 `ConstShard` `-O0`、冷分片极简 5 步 `LIBLLVM_LEVEL_COLD` 与热分片 `-O3`）在内存直出 `.o`，并配合预编译标准库静态包 [std_archive.blood](file:///Users/xwd/Documents/MatrixAges/blood/compiler/emit/std_archive.blood)（1,322L，`libblood_std-<digest>.a` + 反向依赖裁剪）消除标准库重编成本。

---

## 9. 工具链、性能实测回执与包生态

### 9.1 统一 CLI 与内建观测能力

单一可执行文件 `blood` 集成全套研发工作流：

- **代码探索与查询**：`blood map --sig --docs --deps --outline`、`blood show --docs --callers --expanded`（专为 AI Agent 与开发者查接口设计，避免把大段清单抄进 Markdown）。
- **静态检查与死代码清理**：`blood check`、`blood lint --fix --dead`（14+ 语义与性能防踩坑规则，如 `loop_transient_buffer`、`remove_front_in_loop`、`unchecked_hash_mul`、`swappable_str_params`、`silent_try_discard`、`assertless_test`）。
- **Profiling 与基准防回归**：`blood profile` 支持 `--lines`、`--asm`、`--alloc`、`--heap-live`、`--static`、`--prove`（LLVM 前统计残留检查数）、`--against CMD`（交叉配对对比外部程序）以及全命令通用 `--self-profile[-json|-trace]`；`blood bench` 支持 `--save TAG` / `--compare TAG`（指令数/分配/拷贝上涨时直接退出码 2 阻断）以及自动渲染 Markdown 的 JSON 基准回执（`bench/receipts/*.json`）。
- **开发守护与 IDE**：`blood daemon`（常驻后台加速 `check`/`build`）与内置 `blood lsp`。

### 9.2 仓库实测数据摘录（附环境与口径约束）

1. **增量检查与构建速度（[build.json](file:///Users/xwd/Documents/MatrixAges/blood/bench/receipts/build.json)，8-vCPU AMD EPYC 9554P Linux，`blood 0.0.5` vs `rustc 1.100.1`）**：
    - `blood load .`（全仓 3,323 文件改 1 行注释增量）：**`1.63s`**（热态无改动 `0.04s`，全冷 `160.9–186.9s`）。
    - 41 个基准程序套件构建：全冷 `6.57s`，热 store `0.69s`；同机器 `cargo build --release` 全冷 `96.38s`、改 1 行注释增量 `52.27s`。
    - README 报告在 3.6M 行自身代码库中修改单个编译器函数后的 `blood check` 增量耗时约 **`0.2s`**。
2. **WebAssembly 体积与零 `unsafe`（[bench/wasm/README.md](file:///Users/xwd/Documents/MatrixAges/blood/bench/wasm/README.md)，2026-12-22，Blood 0.0.18 vs Rust 1.100.1，6 项独立负载）**：
    - Speed 模式（`opt-level=3`）：Blood `228,558 B`（gzip **`70,195 B`**）vs Rust `255,238 B`（gzip `95,585 B`）；
    - Size 模式（`--opt z` + `wasm-opt -Oz`）：Blood `140,377 B`（gzip **`52,093 B`**）vs Rust `175,300 B`（gzip `71,464 B`）——gzip 压缩后小 **25%–27%**，且 Blood 模块内 **0 处 `unsafe`**、开启默认整数溢出检查（Fowler 校验折叠函数带 `@overflow(wrap)`）。
3. **41 项单核性能套件（[bvr41.json](file:///Users/xwd/Documents/MatrixAges/blood/bench/receipts/bvr41.json)）**：
    - 注：该 JSON 已明确标为 **`historical`**（因后续 `1c3ecb2` 调整了 `str_join` 等测试口径，正待重测）。在 `57ab47d` 历史快照（`x86-64-v3`，41 项对比）中曾测得几何平均耗时为 Rust `std*` 的 `0.412×`、crates+mimalloc 的 `0.894×`（`529.73` vs `570.92 ms`），进程内顺序跑完峰值 RSS `45.4 MiB`；同时暴露了 `u64_to_str` 等因未复用缓冲区而落后 `itoa::Buffer`（`75.03` vs `47.03 ms`）的真实短板。

### 9.3 内置标准库与 70 个第一方包生态

标准库 `std/` 覆盖文本、字节、容器、编码、JSON、时间、系统 I/O（跨平台 `Poll` + Linux `Uring` 自动回退）、`Stdio`/`Env`/`Fs`/`Net`/`Random`、线程任务与同步原语、SIMD 与诊断基准；`pkg/` 提供纯 Blood 实现的原生 GPU GUI 框架（`pkg/ui`，macOS/Linux wgpu/iOS/Web）、无 C 依赖终端 UI（`pkg/tui` + `pkg/terminal`）、纯 Blood SQLite 引擎（`pkg/bsqlite` + `pkg/sql`）与 PostgreSQL/Redis 客户端、`http`/`tls`/`grpc`/`quic`、主流数据格式与压缩算法（deflate/gzip/zstd/brotli/lz4/xz/snappy/zip/tar）、`regex`/`tree_sitter`/`diff`/`fuzzy` 以及 `pkg/verify`。

---

## 10. 诚实边界与已知局限

综合 [SECURITY.md](file:///Users/xwd/Documents/MatrixAges/blood/.github/SECURITY.md)、[traps.md](file:///Users/xwd/Documents/MatrixAges/blood/skills/blood/references/traps.md) 与 [ownership-spec.md](file:///Users/xwd/Documents/MatrixAges/blood/docs/features/ownership-spec.md)，Blood 当前存在以下明确边界：

1. **所有权检查器仍有已知漏洞**：处于 pre-alpha 阶段，仍可能错误放行部分不安全程序；且规则 15（可存储的捕获闭包）尚未落地。
2. **密码学与 TLS 未经审计**：`std.crypto`、`std.hash` BLAKE3、`pkg/tls`（仅 TLS 1.3 且无证书吊销检查）等均未经过独立安全审计，不能直接裸跑生产流量。
3. **无尾调用消除保证**：一般尾位置调用与互递归不保证常量栈空间，深层分发需改写为 `loop (...) { continue(...) }`。
4. **默认映射非抗 HashDoS**：`std.Map` / `std.Set` / `std.OrderedMap` 使用无随机种子的快速确定性哈希；处理不可信外部键必须改用 `std.SecureMap`（SipHash-1-3）。
5. **部分迭代与模式语法缺失**：`Vec` 与 `Map` 无通用 `.iter()`（`Map` 需用 `.for_each`）；位置型枚举匹配不支持 `..`（仅具名花括号变体支持）；无范围/切片模式匹配；无通用 `requires`/`ensures` 静态数学证明；无中央包仓库，完全依托 Git URL + `package.lock`。
6. **Windows 支持为实验性**：`0.x` 期间重点围绕 macOS arm64、Linux x86-64/arm64 与 WebAssembly 打磨。
