# 低垂果实清理计划：内建 `Map`/`Set` 替换手写哈希表、重复文件、无意义转换、原生端序读取、`.with` 推广

> **目标读者**：正在执行 `/goal` 的主控会话
> **创建日期**：2026-12-10
> **性质**：**纯存量清理与 std 小补齐**。不改语言语义，**不需要新 `stage0`**：本计划用到的 `Map`/`Set`、`.with(i, v)`、带类型字面量，当前 `stage0` 都已支持；G2 只是在 std 中新增函数。
> **决策来源（用户 2026-12-10 确认）**：F1、F2、F3、G2 写成清理方案并登记排期；原审计中的 G1（单元素替换）经核实 `.with(i, v)` **已经存在**（全仓 415 处在用），所以由“新语言能力”改为本计划的“存量推广”项。原 G3“追加并取行号”选定方案 A，已并入 [zx_union_switch_literals_find_plan.md](zx_union_switch_literals_find_plan.md) 的 C3。
> **排期约束**：属于**功能/整改波**，不得与 P0 生命周期、ABI、性能修复波混在同一未提交工作树。不依赖新 `stage0`，可以在任意两个波之间插入。建议拆成两波：**波 1 = F2 + F3 + G1 + G2**（机械清理），**波 2 = F1**（单独做，便于性能归因）。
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
- [ ] F1：两个试点表替换完成且指标无回退。
- [ ] F1：其余模块私有探测表替换完成（热路径保留项写明理由）。
