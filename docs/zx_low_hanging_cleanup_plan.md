# 低垂果实清理计划：内建 `Map`/`Set` 替换手写哈希表、重复文件、无意义转换、原生端序读取、`.with` 推广、模块注册表收敛、溢出错误映射、存量死代码检测

> **目标读者**：正在执行 `/goal` 的主控会话
> **创建日期**：2026-12-10
> **性质**：**纯存量清理、std 小补齐与构建/工具整改**。不改语言语义，**基本不需要新 `stage0`**：本计划用到的 `Map`/`Set`、`.with(i, v)`、带类型字面量，当前 `stage0` 都已支持；G2 只是在 std 中新增函数。唯一例外：H1 如果需要给生成器增加前缀回退解析，删除注册表条目要等新 `stage0` 晋升。
> **决策来源（用户 2026-12-10 确认）**：F1、F2、F3、G2 写成清理方案并登记排期；原审计中的 G1（单元素替换）经核实 `.with(i, v)` **已经存在**（全仓 415 处在用），所以由“新语言能力”改为本计划的“存量推广”项。原 G3“追加并取行号”选定方案 A，已并入 [zx_union_switch_literals_find_plan.md](zx_union_switch_literals_find_plan.md) 的 C3。
> **排期约束**：属于**功能/整改波**，不得与 P0 生命周期、ABI、性能修复波混在同一未提交工作树。不依赖新 `stage0`，可以在任意两个波之间插入。建议拆成三波：**波 1 = F2 + F3 + G1 + G2 + H5**（机械清理），**波 2 = F1**（单独做，便于性能归因），**波 3 = H1 + H3 + H4**（构建层、宿主错误映射与工具）。
> **2026-12-10 补充（第三轮审计，用户确认）**：新增 H1（模块说明符注册表改为约定 + 例外表）、H3（宿主 `IntegerOverflow → OutOfMemory` 伪装清理）、H4（存量死代码检测工具）、H5（冗余布尔写法）。H2（包根别名替代深层相对导入）单独成文：[zx_package_root_imports_plan.md](zx_package_root_imports_plan.md)。H1 若需要改生成器的解析逻辑，则该部分需要新 `stage0`，见 H1 步骤。
> **登记位置**：[todos_self_hosted.md](todos_self_hosted.md)「语言能力补齐专项」与 [HANDOFF.md](自举执行计划/HANDOFF.md) §4，由 `/goal` 主控自行安排。

---

## F1：手写线性探测哈希表 → 内建 `Map`/`Set`

### 现状

共享驻留池（`core/integer/index`、`core/integer/wide_index`、`core/bytes/index`、`core/bytes_index`）之外，各模块还手写了 **24 个开放寻址探测实现**（探测文件合计约 1,777 行，另有配套的 `model`/`grow`/`insert` 文件）：

```
compiler/src/backends/hardware/construction/dag/{insert,lookup}.zx
compiler/src/backends/zig/function_sources/updates/find_cache_row.zx
compiler/src/backends/zig/output/type_shards/buckets.zx
compiler/src/backends/zig/store_initializers/index_slots/probe.zx
compiler/src/rx/analysis/gateway/routes/conflicts.zx
compiler/src/rx/analysis/inference/unification/fields/probe.zx
compiler/src/rx/analysis/project/source_graph/construct/probe.zx
compiler/src/rx/schema/keys/claim.zx
compiler/src/verification/call_cache/slot.zx
compiler/src/verification/graph/probe_slot.zx
compiler/src/zx/analysis/semantic/types/index/rechain.zx
compiler/src/zx/modules/compiled/initializer_registry/probe.zx
compiler/src/zx/modules/compiled/validation/exports/index_slot.zx
compiler/src/zx/modules/project/exports/probe.zx
compiler/src/zx/modules/project/load/imports/claim.zx
compiler/src/zx/modules/source_index/probe.zx
genz/src/analysis/references/thread.zx
genz/src/analysis/uniqueness/function/updates/pending/position.zx
genz/src/analysis/uniqueness/memo/table/batch/slot.zx
genz/src/analysis/uniqueness/memo/table/position.zx
genz/src/analysis/uniqueness/sites/{grow_buckets,record_frame}.zx
pkgs/src/workspace/edges/insert_name.zx
```

内建 `Map<`/`Set<` 目前只有 Wave 198 狗食试点的 10 个文件在用（`regular_calls`、`function_files`、`unit_meta`、`signature_plan`）。当时 `select.zx` 换成 `Set<string>` 实测 `6.05s / 240 MB / 12.00 MB`，红线内无回退。

### 为什么要换

- 24 份探测、扩容、终止条件各自实现，有的写了 `steps < cap` 防止死循环，有的没写。
- 每个表配套 3–5 个文件，替换后可以整组物理删除。
- 内建 `Map`/`Set` 的哈希、扩容、唯一性原地更新由编译器统一保证。

### 做法

1. **范围**：只替换上面列出的**模块私有表**。共享驻留池是 S5 规划的 DOD 设施，**保留**。
2. **试点**：先做 `compiler/src/backends/hardware/construction/dag` 和 `pkgs/src/workspace/edges` 两个独立小表。端到端替换后物理删除 `probe`/`grow`/`insert`/`model` 中专属于哈希的部分，实测 `smoke_stage1.py`、冷 `main.json` RSS、产物体积、`ZXC_CHECK_OWNERSHIP` 计数，确认都没有回退。
3. **扩面**：按包推进（`pkgs` → `compiler/rx` → `compiler/zx/modules` → `compiler/verification` → `compiler/backends` → `genz/references`）。
4. **热路径最后做**：`genz/src/analysis/uniqueness/{memo,sites,function/updates}` 和 `compiler/src/zx/analysis/semantic/types/index` 单独一波，单独测性能。如果内建 `Map` 确实慢于专用布局（墙钟或 RSS 超出容差），就保留现状，在代码旁写明理由，并在本计划中标注“保留”。
5. **语义一致**：如果某个表依赖插入顺序或稳定的槽位编号（例如槽位号被当作 id 对外暴露），要先确认替换后行为一致，必要时改用“`Map<K, u32>` + 密集数组”的组合。
6. **刻意保留项（ABI/复合键/热路径）**：
    - `compiler/src/rx/analysis/project/source_graph/construct/probe.zx`：保留——其 `buckets` 由宿主 [source_graph.zig](../packages/compiler/src/rx/analysis/project/source_graph.zig)（`@memcpy(self.paths.buckets, setup.buckets)`）直接拷入共享 Zig/ZX `project.source_index.Map` ABI 供后续 `collect.zig`/`signatures.zig` 原生查询。
    - `compiler/src/backends/zig/output/type_shards/buckets.zx`：保留——固定 64-桶（`bucket_count`）前缀哈希分片划分器（无探测链表、非 `Map` 键值表）。
    - `compiler/src/backends/zig/function_sources/updates/find_cache_row.zx`：保留——`cache_buckets` 直接来自宿主 [modules.zig](../packages/compiler/src/backends/zig/modules.zig) 的 Persistent `Cache` Native ABI。
    - `compiler/src/backends/zig/store_initializers/index_slots/probe.zx`：保留——`buckets` 经 `gateway/bindings/build.rx` 写入 [modules.zig](../packages/compiler/src/backends/zig/modules.zig) Persistent Bindings ABI 并跨增量调用借用 `TextColumn`。
    - `compiler/src/zx/modules/compiled/validation/exports/index_slot.zx`：保留——返回的 `export_index` (`u64[]`) 由宿主 `compiled/host/{input,root}.zig` 通过 `@memcpy` 写入原生导出散列索引（零分配 `u64` 原生 ABI）。
    - `compiler/src/zx/modules/compiled/initializer_registry/probe.zx`：保留——叠加查询 persistent compiled registry 的 native `buckets` + incremental delta `pending.slots`。
    - `compiler/src/zx/modules/project/load/imports/claim.zx`：保留——只读查询并增量叠加 Zig Native `buckets.values` 列，返回连续新增 `slot` 列表而非重建 `Map`。
    - `compiler/src/zx/modules/source_index/probe.zx`：保留——对 `u8[]` key 的原生 Zig/ZX 共享 source index `buckets` 探测（`Set`/`Map` 仅支持 `string` / 标量键）。
    - `compiler/src/verification/call_cache/slot.zx` & `compiler/src/verification/graph/probe_slot.zx`：保留——前者键为 `Digest{ digest, target, terms }` 复合结构体，后者键为 `u8[]` 且 `buckets` 持久化回写 `verification/graph/commit.zx` 宿主状态。
    - `genz/src/analysis/uniqueness/sites/{grow_buckets,record_frame}.zx`：已于 Wave 279（`720ef5799`）拓扑堆归约中整组物理删除，无需替换。
    - `compiler/src/zx/analysis/semantic/types/index/rechain.zx`：保留（热路径）——侵入式多值哈希链表（`buckets` + `next_in_bucket` + `hashes`），同一 64 位结构哈希桶可挂接多个不同类型 ID，内建唯一键 `Map` 无法在不引入每桶动态列表分配的前提下表达。
    - `genz/src/analysis/uniqueness/memo/table/{position.zx,batch/slot.zx}`：保留（热路径）——32 字节原始 SHA-256 `u8[]` 摘要键顺序平铺于 `keys: u8[]` 连续竞技场并通过零拷贝 `memory.borrowU8Range` + `bytes.equals` 探测（内建 `Map` 不支持 `u8[]` 键，在热路径复制为堆 `string` 会破坏零拷贝并抬高 RSS）。
    - `genz/src/analysis/uniqueness/function/updates/pending/position.zx`：保留（热路径）——65+ 位复合三元组键 `(row: u64, slot: u64, output: bool)` 且内置小批量零分配快路径（`updates.length < index_threshold (8)` 时 `buckets = []` 线性扫描零分配；内建 `Map` 仅支持单标量/`string` 键）。

---

## F2：内容完全相同的重复文件

25 组、多出 26 个文件，全文 md5 相同：

| 重复文件组                                                                                                                                                |         行数 |
| --------------------------------------------------------------------------------------------------------------------------------------------------------- | -----------: |
| `cli/src/cli/lint/source/same_format.zx` = `cli/src/cli/lint/source/same_text.zx` = `compiler/src/zx/frontend/syntax/program/order/same_bytes.zx`         |            9 |
| `genz/src/analysis/arena_runtime/declarations/ast/{stmt_pos,method_call,struct_type}.zx` = `genz/src/analysis/map_runtime/declarations/ast/` 下的同名文件 | 14 / 29 / 52 |
| `genz/src/analysis/functions/requests/reference/publish.zx` = `genz/src/analysis/invocation/regular/emission/publish.zx`                                  |           52 |
| `genz/src/analysis/host/node/enqueue/guard.zx` = `genz/src/analysis/host/node/runner/guard.zx`                                                            |           48 |
| `genz/src/analysis/host/node/napi/codec/guard.zx` = `genz/src/analysis/host/node/napi/value/guard.zx`                                                     |           48 |
| `genz/src/analysis/partition/exports/import.zx` = `genz/src/analysis/partition/stub/import.zx`                                                            |           42 |
| `genz/src/analysis/consumer/literal.zx` = `genz/src/analysis/expressions/evaluate/literal_kind.zx`                                                        |           20 |
| `genz/src/analysis/iteration/borrow/walk/traverse.zx` = `genz/src/analysis/iteration/conversion/walk/traverse.zx`                                         |           16 |
| `core/src/integer/index/empty.zx` = `core/src/integer/wide_index/empty.zx`                                                                                |           11 |
| `cli/src/cli/toolchain/workflow/record_staging.zx` = `cli/src/package/store/cache/record_staging.zx`                                                      |           11 |
| `genz/src/analysis/iteration/fields/layout/apply_origin.zx` = `genz/src/analysis/iteration/fields/projection/origin.zx`                                   |            5 |
| 其余 14 组（`index.zx` barrel、`const.zx` 等）                                                                                                            |          1–9 |

**做法**：

- 用 `git ls-files 'packages/*.zx' | xargs md5` 重新生成完整清单，排除 `packages/test`。
- 每组保留语义归属最合理的一份，必要时移到最近的共同父目录；其余物理 `git rm`，并改写所有 import。
- 只有两份 barrel 或 `const.zx` 恰好相同、但属于不同职责的情况，**不合并**（避免制造跨职责依赖），在清单中标注“刻意保留”。
- `arena_runtime` 与 `map_runtime` 的 `declarations/ast` 是两套平行的 AST 构造器，顺带核查**近似重复**，能统一的收敛到同一个共享目录。

#### 复核分类结论（刻意保留与可合并项）

- **已物理合并**：
    - `cli/src/cli/lint/source/same_format.zx` → 合并至 `cli/src/cli/lint/source/same_text.zx`（删除 1 文件）。
    - `genz/src/analysis/consumer/literal.zx` → 合并至 `genz/src/analysis/expressions/evaluate/literal_kind.zx`（删除 1 文件）。
- **刻意保留（字节相同但单态类型/`$store`/包边界不同，强行合并会制造跨职责或跨包耦合）**：
    - `genz/src/analysis/{arena_runtime,map_runtime}/declarations/ast/{wrapper,container_type,std_path,add_fn,struct_type,method_call,stmt_pos}.zx`：绑定各自目录下的 `../model` 中不同的 `State`（且 `container_type`/`add_fn`/`struct_type` 绑定各自 `./append_fields`），ZX 无泛型，保留各属其主。
    - `genz/src/analysis/host/node/{enqueue,runner}/busy.zx` 与 `genz/src/analysis/host/node/{enqueue,napi/codec,napi/value,runner}/guard.zx`：绑定各自 `./model` 的不同 `State` 结构体。
    - `genz/src/analysis/functions/requests/reference/publish.zx` vs `genz/src/analysis/invocation/regular/emission/publish.zx`：绑定各自 `./execute_model` 中不同的 `Output` 结构体。
    - `genz/src/analysis/partition/{exports,stub}/import.zx`、`genz/src/analysis/iteration/{borrow,conversion}/walk/traverse.zx`、`genz/src/analysis/iteration/fields/{layout/apply_origin,projection/origin}.zx`：绑定各自 `./model`、`../model` 或 `./advance`。
    - `core/src/integer/{index,wide_index}/empty.zx`：`Index` 中 `keys` 分别为 `u32[]` 与 `u64[]`（不同导出输出类型）。
    - `cli/src/cli/toolchain/workflow/record_staging.zx` vs `cli/src/package/store/cache/record_staging.zx`：绑定不同包的 `$store.staging`。
    - 跨包或各自职责偶合的 `const.zx` / `index.zx` / `empty_response.zx` / `same_bytes.zx` / `description.zx` / `path.zx` / `translation_digest.zx` / `stamp.zx` / `declaration/expression publish.zx` / `schema/{module,selection}/model.zx`：跨越独立模块/包边界，刻意保留。

---

## F3：无意义的转换调用

| 写法                                                                                                |   次数 | 改为                                                                                                                                                       |
| --------------------------------------------------------------------------------------------------- | -----: | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `integers.narrow(0)`、`integers.narrow(1)`                                                          | 26 / 3 | 有类型的字面量：在有目标类型的位置直接写 `0`；在 `const` 绑定上加注解，例如 `const x: u32 = 0`                                                             |
| `integers.widen(0)`                                                                                 |      2 | 同上                                                                                                                                                       |
| `integers.narrowByte(integers.widen(x))`、`integers.narrow(integers.widenByte(x))` 等“先拓宽再变窄” |     13 | 本质是 u32 → u8 等跨宽度变窄：在 `std:integer` 增加直接变窄函数（如 `narrowByteFrom32`），或者等 ergonomics 的 `.tryU8` 落地后统一替换；本波先评估，不强改 |
| `integers.widen(integers.narrow(x))`                                                                |     14 | 本质是一次 u32 范围检查：逐个确认意图，多余的删除，需要的改成显式范围校验                                                                                  |

用语义识别 + span 级改写，不用正则。

---

## G1：推广已有的 `.with(i, v)` 替换 `splice` 单元素替换

`xs.with(i, v)` 已经是内建方法，直接返回 `T[]`（例如 `frames.with(index, {...})`、`it.items.with(it.j, ...)`，全仓 415 处）。但仍有**约 75 处** `xs.splice(i, 1, [v])[0]`，例如：

```ts
state.readable.splice(row, 1, [resolved.readable])[0]
cursor.frames.splice(top, 1, [{ ...frame, target: work.value }])
```

**做法**：只改写“删除 1 个、插入恰好 1 个元素，并取 `[0]`”的写法。插入多个元素、或使用 `[1]` 被删元素的情况不动。改写前后生成代码应当等价（`.with` 走 `ListUpdate`，列表独占时原地写入），用 `ZXC_CHECK_OWNERSHIP` 确认计数不增加。

---

## G2：热路径的原生端序读取与 `readU16`

### 现状

- 6 个列/行读取热点：`core/src/column_view/{u16,u32,u64,list/u32}.zx`、`core/src/constant/payload_word.zx`、`genz/src/ast/rows/read_position.zx`。每次读取都调用一次 `os.endianness()`（`.d.zx` 外部函数，返回 `"LE"`/`"BE"`），再做字符串比较。`core/column_view` 被 171 个文件导入。
- `std:bytes` 没有 `readU16`，[column_view/u16.zx](../packages/core/src/column_view/u16.zx) 只能手写 `widenByte` 加 `* 256` 拼接，再 `narrowShort`，与 u32 版的写法不一致。

### 做法

1. `std:bytes` 新增 `readU16(in, offset, little_endian)`、`readU16Le`，以及原生端序版本 `readU16Native`/`readU32Native`/`readU64Native`（Zig 侧用 `builtin.cpu.arch.endian()` 在编译期确定，越界语义与现有 `readU32` 一致）。同步更新 [bytes.d.zx](../packages/std/interfaces/bytes.d.zx) 和 [bytes.zig](../packages/std/src/bytes.zig)，并补 std 单测。
2. 改写上面 6 个文件，去掉运行时字符串比较和 u16 的手写字节拼接。
3. **std 越界核查**：新增函数只是纯值读取，不导出 `mutable_opaque`，也不是原子原语，符合 AGENTS.md 四类越界约束。
4. 改完实测冷 `main.json`。即使 LLVM 已经折叠了这次字符串比较，统一实现本身仍然有价值；如果测出性能提升，要在波次记录中写明。

---

## H1：模块说明符注册表改为“约定 + 例外表”

### 现状

- [compiler/build/source_packages.zig](../packages/compiler/build/source_packages.zig) 手工登记 212 条 `.{ .specifier, .entry }`，由 [parser.zig](../packages/compiler/build/parser.zig) 写入生成清单的 `packages` 字段交给生成器。其中 **195 条是恒等映射**（specifier 就是去掉扩展名的 entry）。按前缀统计：`core/` 187 条、`genz/` 21 条、`compiler/` 2 条、`lint/` 2 条。该文件累计 116 次提交。
- 少数是路径对不上的别名，例如 `compiler/error_effects` → `core/error_effects/analyze.zx`、`compiler/type_name` → `zx/frontend/type_name/normalize.zx`。
- 同一份清单的 `roots` 已经带前缀（`lint/`、`core/`、`genz/`，见 `parser.zig` 的 `manifest_roots`），理论上足以按前缀解析。
- `cli/build/source.json`（42 个 root、43 条 packages）和 `pkgs/build/source.json`（10 个 root、12 条 packages）是同一机制的 JSON 版本。

### 做法

1. **先确认生成器行为**：在生成器（`stage0`）中定位裸说明符的解析逻辑（`compiler/src/zx/modules/path`、`source_graph`）。如果已经支持“未登记时按 `roots` 前缀解析”，直接进入第 3 步。
2. **如果不支持**：给解析器增加“按 root 前缀回退解析 `<prefix><path>` → `<root>/<path>.zx|.rx`”。这是编译器改动，必须等**新 `stage0` 晋升后**才能删除注册表条目；可以并入任意一次已排期的合并 Tier 2。
3. **删除恒等条目**：`source_packages.zig` 只保留确有必要的例外。逐条评估别名能否改成真实路径（同步改写消费方 import）。能改的就删掉别名，目标是整个文件接近清空，甚至物理删除。
4. **公开接口控制**：如果注册表还承担“哪些模块允许被跨包导入”的白名单职责，就改为在包清单中声明 `exports`（数据），不再逐条手写 Zig。
5. `cli`/`pkgs` 的 `source.json` 按同一规则收敛：`packages` 中的恒等映射删除，只保留例外。
6. **验收**：生成结果逐字节不变（同一输入生成的 Zig 文件零差异），`smoke_stage1.py` 通过。预计删除约 195 行生产 Zig，在波次记录中登记。

> **进度（Wave 294 完成编译器侧前缀解析 + 全清单零差异证明；删表等待下一次合并 Tier 2 晋升 `stage0`）**：Wave 294 已确认固定 `stage0` (`w280-stage3`) 尚未支持未登记恒等映射回退，已于编译器端补齐 ZX/RX 四处前缀约定解析（`target/package/{prefix,convention}.zx`、`execution/delivery/*`、`target/host.zig`、`source_graph` 含 `<Call module>` 回退 `.zx`、`dependency_graph` 与 `resident/modules.zig`），并以 `w294-stage1` 实测剥离 `main`/`execution`/`io`/`host` 清单全部 202 条恒等映射（仅保留 11 条别名）与全量清单逐字节零差异（`9,872` 个 `.zig` 文件 `0` 差异）且 `smoke_stage1.py` 通过（`11.20s / 253MB / 11.31MB`）。待下一次合并 Tier 2 晋升新 `stage0` 后，立即执行第 3–5 步物理清理 `source_packages.zig` 与 `cli`/`pkgs` `source.json` 恒等条目。

---

## H3：宿主 `IntegerOverflow → OutOfMemory` 伪装清理

### 现状

57 处 Zig 写着（涉及提到 `IntegerOverflow` 的 77 个 Zig 文件）：

```zig
error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
```

编译器自身的整数溢出 bug 因此会被报告成“内存不足”。整数拓宽方案和 C3 `append` 只约束“新增”的映射，存量由本节清理。

### 做法

1. 在宿主错误集中新增独立错误 `error.InternalOverflow`（保留源错误名时，也可以直接透出 `error.IntegerOverflow`，二选一并全仓统一）。
2. 57 处统一改为映射到该错误；`Overflow` 与 `IntegerOverflow` 同等处理。沿调用链修正受影响的错误集声明。
3. CLI 顶层把该错误输出为“内部整数溢出（编译器缺陷）”，并尽可能附上阶段或入口名，不再提示内存不足。
4. `scripts/check_repo_rules.py` 增加规则：禁止新增 `IntegerOverflow`/`Overflow` → `OutOfMemory` 的映射，并补对应的脚本测试（`scripts/test_repo_rules.py`）。
5. 不改变成功路径；受影响包的定向测试中，如果有断言依赖“OOM”文案，只按新错误名更新期望错误，**不得放宽或删除断言**。

---

## H4：存量死代码检测工具

### 现状

`audit_wave.py` 的 `unref` 只检查**本波新增**的 `.rx`/`.zx`（`unref_new_rxzx`），存量死文件和死导出不会被发现。粗扫发现约 60 个导出常量（如 `compiler/src/zx/modules/bootstrap_constants.zx` 的一批 `generation_cache_*`、`genz/src/ast/fresh/const.zx` 的 `bytes_per_word`）和 8 个导出类型（如 `AdmitPathInput`、`RowTarget`、`ScopeRange`）在 ZX/RX/Zig 中都没有引用。但粗扫对相对路径和各类注册表的解析噪声很大，**不能作为删除依据**。

### 做法

1. 由编译器基于**真实模块图**输出报告：未被任何入口（`entries.zig`、各注册表、RX `Call`/`Import`/`Type.from`、宿主 facade）可达的文件，以及未被任何可达模块引用的导出常量、类型、枚举。可以作为 `zxc check` 的一个诊断模式（如 `--report-unreferenced`）。
2. `scripts/check_repo_rules.py` 接入该报告：先作为 warning；存量清零后升为硬门禁，并把 `audit_wave.py` 的 `unref` 从“仅新增”扩展到全量。
3. 按报告逐个确认后物理删除死文件和死导出。被宿主、测试或生成物间接使用的误报项，要把使用关系补进模块图，不能靠白名单压掉。
4. 本项只改工具和脚本；如果需要编译器新增诊断模式，遵守自举顺序（新模式只用于报告，不影响生成结果）。
5. **工具落地现状（Wave 295–296）**：Wave 295 落地 `compiler.unreferenced`（[unreferenced.zig](../packages/compiler/src/zx/modules/unreferenced.zig)）、`ZXC_REPORT_UNREFERENCED`、`zxc check --report-unreferenced`、[report_unreferenced.py](../scripts/report_unreferenced.py) 与 `check_repo_rules.py` warning 钩子；Wave 296 将 `packages/test` 的额外 RX/ZX 入口（`parser_manifest.ts`、`ir/effects`、`ownership/lifetimes/source`、`types_sharding`、`bytes_index`、`u64_map`）接入 `report_unreferenced.py` 真实模块图（修复 `access.zx:11` `copy(...)`），核准并物理删除全部 **`433`** 个确认死 `.zx`/`.rx` 文件（`compiler` 237 / `genz` 141 / `core` 34 / `cli` 12 / `pkgs` 9）及 `source_packages.zig`、`pkgs` 失效注册条目，**7 清单实测 `unreferenced_files` 已归零（`433 -> 0`，`12,463 / 12,518` 可达）**；下波清理剩余 `211` 个未引用导出并将 `check_repo_rules.py` 与 `audit_wave.py` `unref` 升为全仓硬门禁。

---

## H5：冗余布尔写法

- 34 处 `x == true` / `x != false` 一类比较，4 处 `c ? true : false`。
- 增加语法级 lint：只对类型为 `bool`（非 `bool?`）的操作数报告。可选布尔的 `== true` 有语义（排除 `null`），必须保留。
- 按 span 改写：`x == true` → `x`、`x == false` → `!x`、`c ? true : false` → `c`。

---

## 门禁与验收

- 每波必过：按当前阶段口径执行 `audit_wave.py`、`check_repo_rules.py`；受影响包的定向测试；改动触及 `compiler`/`genz`/`core` 时，增量编译 `stage1` 并通过 `smoke_stage1.py` 默认红线（严禁 `--allow-perf-regression`）。
- F1 每替换一个表，都要跑该表所在子系统的定向测试；热路径表单独记录墙钟和 RSS。
- 四类越界零新增，`unref == 0`，删除文件后不能留下悬空 import。
- 任一波相对固定基线出现 RSS > 1.5x 或墙钟 > +3s，立即回退该表或该项。

---

## 完成判据

- [ ] F2：精确重复文件清零（刻意保留项已标注）。
- [ ] F3：字面量转换和无意义的来回转换清理完成。
- [ ] G1：`splice(i, 1, [v])[0]` 单元素替换全部改为 `.with(i, v)`。
- [ ] G2：`readU16`/原生端序读取落地，6 个热点文件改写完成。
- [x] F1：两个试点表替换完成且指标无回退。
- [x] F1：其余模块私有探测表替换完成（热路径保留项写明理由）。
- [ ] H5：冗余布尔写法 lint 上线并清零。
- [ ] H1：模块说明符按前缀约定解析，`source_packages.zig` 与 `cli`/`pkgs` 的 `source.json` 只保留例外，生成结果零差异。
- [x] H3：57 处 `IntegerOverflow → OutOfMemory` 替换为独立错误，禁止新增规则上线。
- [ ] H4：基于模块图的存量未引用报告上线，存量死文件/死导出清零后升为硬门禁。
