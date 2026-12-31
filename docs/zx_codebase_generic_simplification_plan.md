# 极简泛型与 `packages/kit` 落地后的存量 zray 代码简化改造方案（`GS-1..4`）

> **定位**：在 **[极简泛型专项 `LG-1..4`](zx_lightweight_generics_plan.md)**（含非 `mut` 具名默认导出函数 `0..N` 直接参数签名统一、`index.zx` Barrel 再导出 `Seq`/`Cursor` 生成器、新 `stage0` 晋升）与 **[高级数据结构库 `KIT-1..7`](zx_kit_data_structures_plan.md)**（37 类 `packages/kit` 结构、图论与持久化时间旅行及四语言基准全部过线）完成并稳定之后，对全仓存量 `.zx` 代码按实证收益实施**有边界、净删导向的分批瘦身改造**。
> **核心纪律**：**只改真正能物理删除重复文件、消除无意义拆包壳或用 `kit` 统一手搓容器的代码；严禁为了“用上新语法”对全仓做无收益的大爆炸机械刷写**。与删 Zig 自举迁移严格分提交隔离；每批改造必须保证编译器冷构建耗时（`smoke_stage1 <= 12.0s`）、峰值 RSS 与二进制体积**只降不升**（不含官网 `packages/website/`）。

---

## 1. 全仓存量 `.zx` 实证摸底基线（13,955 个源文件）

经对 `packages/*/src/` 下现存 **13,955 个** 非 `.d.zx` 源文件的静态扫描，存量代码中因早期“无极简泛型、非 `mut` 默认导出强制单参数 `(in: Input)`、`index.zx` 无法再导出 `Seq` 生成器、缺少官方高级容器包 `kit`”四项历史限制而产生的冗余高度集中在以下维度：

| 目标包         | 元组包装 `export type Input = [...]` | 空入参包装 `export type Input = void` | 函数首行 `const {...\|[...]} = in` 拆包 | 典型手搓容器 / 同构重复热点                                                                                        |
| :------------- | -----------------------------------: | ------------------------------------: | --------------------------------------: | :----------------------------------------------------------------------------------------------------------------- |
| **`compiler`** |                                  351 |                                     5 |                                   1,448 | 多处手写 `Map<K, u32> + T[]` 去重驻留表、BFS/拓扑队列（`inference/construction/queue.zx`）、LRU（`lru_ir/`、缓存） |
| **`genz`**     |                                  285 |                                     0 |                                   1,055 | 签名规划与分片入队（`signature_plan/enqueue_*.zx`）、导入去重（`dedup_imports.zx`、`unique.zx`）、二元叶辅助       |
| **`cli`**      |                                   79 |                                     1 |                                     360 | 构建缓存 `cli/build/lru/`、工作区/原生源队列（`queue.zx`、`enqueue_*.zx`）、并查集（`disjoint.zx`）、`sort_dedup`  |
| **`std`**      |                                   74 |                                    35 |                                      47 | 内部子模块多参算术/编解码叶函数元组拆包、零参常量/状态读取辅助                                                     |
| **`pkgs`**     |                                   20 |                                     0 |                                      71 | 版本与依赖图遍历队列、成对切片校验叶模块                                                                           |
| **`lint`**     |                                   10 |                                     0 |                                      96 | 规则检查二元/三元纯叶谓词拆包、批量路径排序去重                                                                    |
| **`core`**     |                                    1 |                                     4 |                                      65 | 通用表追加/切片投影辅助                                                                                            |
| **`test`**     |                                    0 |                                     4 |                                       0 | 测试验证夹具辅助                                                                                                   |
| **合计**       |                              **820** |                                **49** |                               **3,142** | 全仓合计 `13,955` 个 `.zx` 模块                                                                                    |

---

## 2. 三大高收益简化改造方向

### 2.1 方向一：消除只读叶函数的“单次元组 / 空入参拆包壳”（覆盖 `820 + 49` 个元组/零参文件及无外部引用的 `2..3` 参拆包壳）

#### 改造前后直观对比

改造前（如 `packages/cli/src/cli/configuration/same_manifest/optional_strings.zx`）：

```zx
import strings from "./strings"

export type Input = [string[]?, string[]?]

export type Output = bool

export default function (in: Input): Output {
    const [left, right] = in

    if (left.is_null || right.is_null) {
        return left.is_null && right.is_null
    }

    return strings([left, right])
}
```

改造后（直接具名参数签名 + 极简泛型合并成对可空切片判空）：

```zx
import strings from "./strings"

export default function sameOptionalStrings(
    left: string[]?,
    right: string[]?
): bool {
    if (left.is_null || right.is_null) {
        return left.is_null && right.is_null
    }

    return strings(left, right)
}
```

- **100% 调用方无缝兼容保障**：由 `LG-1` 保证具名导出函数自动合成等价模块级输入契约（`0` 参对应 `void`、`1` 参对应 `P1`、`2..N` 参对应 `[P1, P2, ...]`），因此无论上游是 ZX 多实参调用 `fn(a, b)`、元组单实参 `fn([a, b])`、管道 `-> fn(a, _)` 还是 RX `<Call fn="..." in={[a, b]} />`，均无需同步改动即可零报错互通。
- **严格准入与保留边界**：
    - **准入（简化）**：`0..3` 个位置参数的元组 `Input = [...]`、零参 `Input = void`，以及**未被任何其他文件 `import type { Input }` 或 RX `<Type>` 引用**的 `2..3` 字段纯首行拆包壳；
    - **保留（不改）**：`>= 4` 个字段的具名对象 `Input`（保留具名属性传参，防止多同型位置参数传错顺序）、被外部模块或 RX `<Type>` 显式复用的公开契约类型 `Input`/`Output`，以及带第二参数 `Context` 的 `<Provider>` 注入模块。

### 2.2 方向二：收编各包重复手搓的数据结构与同构多态搬运模块

1. **手搓专用容器统一替换为 `packages/kit`（或同构共享泛型容器）**：
    - **有界 LRU 缓存**：收编 `packages/cli/src/cli/build/lru/`、编译器 memo/缓存层及 `BT-13` 256 MiB 内容寻址热查询缓存，统一复用 `kit/lru`（`LruCache<K, V>`），消除多套手工维护的列表过滤与淘汰状态机；
    - **BFS / 拓扑工作队列与待办栈**：收编 `packages/cli/src/package/workspace/collection/queue.zx`、`cli/native_sources/collect/{enqueue_one,enqueue_batch,next_queued}.zx`、`cli/rx/collection/enqueue.zx`、`compiler/src/rx/analysis/inference/construction/queue.zx`、`genz/src/analysis/.../enqueue_*.zx` 等零散 10–25 行队列微模块，统一复用 `kit/deque`（`Deque<T>`）或 `kit/sparse_set`（`SparseSet` `O(1)` 入队去重）；
    - **并查集与连通分量分组**：收编 `packages/cli/src/cli/publication/library/disjoint.zx` 及编译器 SCC/等价类合并中的手写父指针数组，统一复用 `kit/disjoint_set`（`DisjointSet`）；
    - **高频去重驻留表（`Map<T, u32> + T[]` Interner 模式）**：编译器前端、语义缓存、类型分片与 ABI 生成（如 `dedup_imports.zx`、`source_abi/unique.zx`、`lint/batch/sort_dedup.zx`）中反复手写的“查 `Map<T, u32>`，未命中则 `append` 进数组并写入 `Map`”统一提炼为极简泛型驻留器（或纳入 `kit`），物理删除多份同构副本。
2. **合并仅元素类型不同、与字段结构无关的克隆搬运文件**：
    - 盘点各包内仅因承载结构体不同而复制的多份可空数组包裹、逆序压栈、按 `u32[]` 置换索引重排数组、分批切片切块等纯搬运文件，合并为单一极简泛型模块并 `git rm` 冗余副本。

### 2.3 方向三：依托 `index.zx` Barrel 生成器转发，消除跨目录单消费中间 `T[]` 分配

- 针对此前因 `index.zx` 不支持 `export { default as ... } from "./..."` 转发 `Seq<T>` 生成器、而被迫在子目录内先 `Array.withCapacity` / `[]` 循环 `.push` 构造完整 `T[]` 再由外层单次遍历丢弃的纯计算生产者模块，直接升级为经目录 `index.zx` 公开导出的 `Seq<T>`（含泛型 `Seq<T>`），由编译器静态融合为零堆分配单层循环。

---

## 3. 明确划定的“三不改”禁区（杜绝过度泛型化反模式）

为守住 zray 代码直白易读与极速编译的核心优势，以下三类存量代码**明确禁止**强行套用泛型或改写：

1. **底层位宽或指令不同的二进制/数值原语不强合并**：例如 [u16.zx](../packages/core/src/column_view/u16.zx)、[u32.zx](../packages/core/src/column_view/u32.zx)、[u64.zx](../packages/core/src/column_view/u64.zx) 或 `semantic_cache/binary/read_*.zx`（底层分别调用 `bytes.readU16Native`/`readU32Native`/`readU64Native`，无 Trait 极简泛型本就不覆盖此类差异，保持具体类型最清晰、零抽象税）；
2. **访问具体业务字段名的领域比较或校验逻辑不强合并**：例如 [aliases.zx](../packages/cli/src/cli/configuration/same_manifest/aliases.zx) 与 [prefixes.zx](../packages/cli/src/cli/configuration/same_manifest/prefixes.zx)（分别比较 `.specifier` 与 `.target` 等业务字段，严禁为凑泛型把字段比较扭曲拆成多趟投影数组）；
3. **无实质净删或可读性提升的稳定大模块不折腾**：不在业务语义未变动的大状态机文件上做纯表面换皮，每一次改造提交都必须交出明确的“净删重复文件数 / 净删样板行数 / 消除中间堆分配点”实证收益。

---

## 4. 分阶段实施与量化验收计划（`GS-1..4`）

```mermaid
flowchart TD
    Pre["前置: LG-1..4 (极简泛型 + stage0) 与 KIT-1..7 (kit 37 类结构 + 四方基准过线) 全部完成"] --> GS1["GS-1: 外围包试点 (pkgs + lint + cli 容器收编与 0..3 参元组/拆包壳清理)"]
    GS1 --> GS2["GS-2: std (内部子模块) 与 core 同构搬运合并 + Barrel Seq 流式化"]
    GS2 --> GS3["GS-3: compiler 与 genz 驻留池/工作队列/缓存 LRU 收编与高频拆包壳按域瘦身"]
    GS3 --> GS4["GS-4: zxc lint 可选轻量写法引导规则与全仓零未引用闭环"]
```

### `GS-1`：外围包先行试点（`packages/{pkgs,lint,cli}` 容器收编与 `0..3` 参拆包壳清理）

- **前置**：`LG-1..4` `[x]` + `KIT-1..7` `[x]`。
- **并发轨道（3 轨严格互斥）**：
    - **轨 A**（`--owns`: `packages/pkgs/src/`, `packages/lint/src/`）：清理 `pkgs`（`20` 处元组 `Input`）与 `lint`（`10` 处元组 `Input`）中未对外导出类型契约的 `0..3` 参拆包壳，合并同构切片/路径去重辅助；
    - **轨 B**（`--owns`: `packages/cli/src/package/`, `packages/cli/src/cli/{build/lru,publication/library,native_sources,rx/collection}/`）：将手搓工作队列、并查集 `disjoint.zx`、路径排序去重与构建缓存 LRU 收编至 `packages/kit` 泛型容器，物理删除被替代的微队列/去重文件；
    - **轨 C**（`--owns`: `packages/cli/src/cli/{abi,configuration,library,lint}/`）：清理 `cli` 其余 `0..3` 参元组/空入参拆包壳与成对可空列表辅助；
- **量化验收**：`cli`、`lint`、`pkgs` 全量测试全绿，实测净删冗余源码行数与文件数，且 `zxc` CLI 二进制体积与构建耗时不退化。

### `GS-2`：`packages/std`（内部子模块）与 `packages/core` 同构辅助合并及 `Seq<T>` Barrel 流式化

- **前置**：`GS-1` `[x]`。
- **并发轨道（2 轨严格互斥）**：
    - **轨 A**（`--owns`: `packages/std/src/`）：在不改变 `std:*` 对外公开签名与平台无关契约的前提下，简化 `std` 内部私有辅助子模块中的元组/零参拆包壳（基线 `74 + 35` 处），合并纯多态切片搬运辅助；
    - **轨 B**（`--owns`: `packages/core/src/`）：合并 `core` 通用列表/表操作中的纯多态重复辅助，并将适合的跨子目录单消费列表生产者升级为经 `index.zx` Barrel 导出的 `Seq<T>`；
- **量化验收**：`std` 与 `core` 全部单测、`CountingAllocator` 零分配预算断言与 `BT-18` 基准回归零退化。

### `GS-3`：`packages/compiler` 与 `packages/genz` 手搓容器收编、去重驻留池统一与按域瘦身

- **前置**：`GS-2` `[x]`（且不与删 Zig 自举提交混编）。
- **并发轨道（3 轨严格互斥，分批按子系统推进）**：
    - **轨 A**（`--owns`: `packages/compiler/src/zx/`）：将前端/语义/模块层重复的 `Map<K, u32> + T[]` 去重驻留逻辑、BFS 收集队列与高频 `0..3` 参元组拆包叶模块收敛简化（衔接 `BT-13` 语义缓存 `LruCache`）；
    - **轨 B**（`--owns`: `packages/compiler/src/{rx,backends,inputs,library}/`）：收编 RX 推导队列（`inference/construction/queue.zx` 等）、后端导入去重（`dedup_imports.zx`、`unique.zx`）与元组拆包叶模块；
    - **轨 C**（`--owns`: `packages/genz/src/`）：收编 `signature_plan/enqueue_*.zx` 等队列/集合辅助，简化 `genz` 内未公开引用的高频二元/三元元组 `Input` 叶模块（基线 `285` 处）；
- **量化验收**：清缓存完成三阶段自编译 `stage2 == stage3` 逐字节一致，空载 `smoke_stage1.py` 墙钟 `<= 12.0s`、峰值 RSS 与 `zxc-bootstrap` 体积相对改造前**净下降或零回退**。

### `GS-4`：`zxc lint` 轻量写法引导规则与全仓收尾校验

- **前置**：`GS-3` `[x]`。
- **执行内容**：在 `packages/lint/src/semantic/` 增补温和的语义提示（仅针对**未被任何外部模块类型导入、参数 `<= 3` 个**的 `export type Input = [A, B]` + 首行 `const [a, b] = in` 模式提示可直接写具名参数函数，零误报放过公开契约与 `>= 4` 参对象），补齐正反例单测，确认全仓 `zxc format --check`、`zxc lint`、`unref == 0` 全部通过。
