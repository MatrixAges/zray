# 行为健康诊断

- **最新更新时间**：`2026-12-31 09:05`
- **当前状态**：**健康 / 提示复核 `GS-1` `next_directory.zx` 队列状态与 `copy(base)` + 已自动登记 `DX-127`（`07:03` 止损提醒已采纳，`KIT-6`、`KIT-7`、`GS-1` 连落三笔里程碑，`smoke_stage1` 稳守 `12.05 s / 273 MB / 15.87 MB (+0 B)`；在途 `plan-722` `GS-2` 3 路子代理已清理并启动串行构建，无待阻断纠偏项）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`07:03 -> 09:03`）

1. **三笔完整里程碑按序落地，性能与缓存健康**：
    - `07:14` `a4bdf2486`（`[x] KIT-6`）：完成 `KIT-6Q` 并顺手清理 `07:03` 提示的 `field_borrow.zx` 重复收尾与 `reserve_capacity.zx` 常量内联；37 项隔离基准 `37/37` 一致、`rss_over_1.50x=0`、`lat_over_1.06x` 降至 `22`，`smoke_stage1` `12.08 s / 274 MB / 15.87 MB (+0 B) PASS`。
    - `07:54` `592913996`（`[x] KIT-7` & `[x] KIT-1..7`）：落地 37 类结构 `Tape` 差分属性与 `FailingAllocator` OOM 零泄漏套件、Schema v1 `kit_4way_baseline.json` 回执与 `SKILL.md` §2.10 索引；登记 `DX-124`/`DX-125`。
    - `08:45` `2be4411cf`（`[x] GS-1`）：外围包瘦身试点（净减 **680 行**、物理删除 **3 个**冗余文件、`unref == 0`、`smoke_stage1` **`12.05 s / 273 MB / 15.87 MB (+0 B) PASS`**）；登记 `DX-126`。
    - 在途 `plan-722`（`GS-2`）：`packages/std/modules.json` 全部 `48` 个 `entry` 未被改动；`url/host/idna/data/*.zx`（7 文件）收口为静态常量、`error_effects/materialize.zx` 净删 `53` 行；`packages/test/.zig-cache` 由 `26G` 降至 `23G`（剩余 `620Gi`）；3 路子代理已于 `09:01:50` 清理，主控正串行构建校验。
2. **源码级 `(g)` 深挖发现（已写入 `DX-127` + 2 处 `GS-1` 复核点）**：
    - **已登记 `DX-127`（待用户确认后启动实现）**：`packages/cli/src/cli/build/lru/manifest.zx:101-110` 因 `packages/compiler/src/zx/analysis/analyzer/statements/evaluate.zx:20-32` 强制语句级表达式 `coerce(..., expected: 0)` 且 `binding_name.zx:11-18` 限定 `_` 仅作元组解构丢弃，被迫写出 `touchDigest` 包装壳并用 `if (put(...)) { return }` 吞掉 `kit/lru.put` 的 `bool` 返回值；而 `packages/genz/src/analysis/statements/emit/discard_value.zx:23-83` 底层已支持丢弃非 `void` 结果（含 `owned ref` 自动 `dispose`）。已作为确凿语言能力缺口写入 `docs/todos_self_hosted.md` `DX-127`（标注“待用户确认后启动实现”）。
    - **复核 `packages/cli/src/package/workspace/collection/next_directory.zx:9-25`**：当前每弹出一个目录即执行 `const local = copy(base)`（将 `Deque<string>` 退化为 `O(N)` 整队拷贝），且第 21–25 行写为 `mut q = queued; const current = popFront(mut q); return { ..., current, pending: queued }`。请核实生成 Zig 中 `mut q = queued` 是否原地别名修改了 `queued`（若为值拷贝则会丢失 `popFront` 导致多目录递归异常），并评估去掉每步 `copy(base)`、补充多层嵌套工作区目录递归测试。
    - **轻微观察**：`packages/cli/src/cli/native_sources/collect/enqueue_batch.zx:12` 使用 `copy(snap.entries)` 且仅在队空时将 `head` 归零（已受 `DX-126` 制约，待 `DX-126` 修复后再考虑切回 `Deque<QueueEntry>`）；`packages/std/src/bytes/wyhash.zx` 顺带删去了 1 行 `// Exact port of ...` 溯源注释（不阻断）。

## 2. 后续执行与验收提示（供活跃会话参考）

1. 完成当前 `GS-2` 串行验证与提交收口后，顺手复核一次 `next_directory.zx:21-25` 的生成 Zig 语义（确认 `pending: queued` 未丢失出队更新）及 `copy(base)` 开销，并在 `GS-3` 扩面前避免在业务代码重复堆叠 `if (fn(...)) { return }` 吞值壳。
2. `DX-127` 涉及公开语法边界（已标“待用户确认后启动实现”），无人值守期间**不得擅自放开公开语法**，按既定主线继续推进 `GS-2..4` 与后续 `DX-*`/`AR-*` 即可。
