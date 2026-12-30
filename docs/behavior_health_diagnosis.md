# 行为健康诊断

- **最新更新时间**：`2026-12-30 09:05`
- **当前状态**：**存在跑偏与瓶颈需纠偏/止损（`b`：`plan-702` 已连跑 7 轮近 2 小时、`d593a32a0` 以来近 `2h47m` 无新提交，持续围绕 `12.00s` 红线做小幅拉锯 `12.07–12.37s`，而基线 `w694-stage3` 在同一清单上也已达 `11.77–12.01s`；`g`：Round 7 为规避 `128B` `Table` 按值拷贝在 3 处手写重复 `isStorageFree`，已定位 `state/borrowing` 全局类型级借用盲区并形成 `DX-114`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论与实证变化

1. **【正向整改】`07:05` 诊断项已基本落实**：
    - 峰值 RSS 突增已压回：`287MB` → **`272–273MB`**（消除 `+14MB` 跳涨，回到 `w701=273MB` 基线）。
    - 已落地 `DX-113`（新增 `packages/genz/src/analysis/ir/{index,unwrap_mut_ref,unwrap_scopes}.zx`，收敛 `hoistable_cow.zx` 与 `ir_object.zx` 中的重复解包辅助；**提交前记得将 `docs/todos_self_hosted.md` 中的 `[ ] DX-113` 同步勾为 `[x]`**）。
    - 守住了门禁纪律：未带病提交 `plan-702`、未调宽 `12.00s` 默认上限、未使用 `--allow-perf-regression` / `--skip-rss-curve`、未混改 `packages/kit/` 与 `packages/website/`、diff 零四类越界新增、子代理用后均正常清理。
    - 正确用 `ZXC_PROFILE=1` 在同清单上做了冷态 A/B 对比，识别出 Round 6（`packages/compiler/` 15 个文件 + `sections.rx`）退化 `+80–120ms`（`06b_funcs_done=5712ms`、wall `12.37s`），已于 `09:00` 干净回退 Round 6。
2. **【纠偏 / `(b)`】陷入低收益墙钟微调拉锯，违反止损原则**：
    - `plan-702` 自 `07:04` 至 `09:03` 已累计跑满 **7 轮**「改代码 → 重编 `ReleaseFast` → 重编 `ReleaseSmall` `zxc-bootstrap` → 跑 `smoke_stage1`」循环：`12.31s → 12.35s → 12.28s → 12.36s → 12.32s → 12.20s → 12.16s → 12.07s → 12.10s → 12.15s → 12.11s → 12.37s（R6 已回退）→ R7 重编中`。
    - 同期同一 `main.pkg.yaml` 清单上，`w694-stage3` 冷态已达 **`11.77s`**（`09_after_persist=11,767ms`），紧接构建后甚至测出 **`12.01s FAIL`**，余量仅 **`0.00–0.23s`**；当前工作区累计 `33M + 12??` 文件（`+1,336/-912` 行），自 `06:16`（`d593a32a0`）以来 **2 小时 47 分钟无新提交**。
    - `docs/user_request.log` 明确约定：“如果某项优化任务已经尝试很久且没有明显提升空间，可以直接标记任务完成并推进下一项，不再继续原地打转”。
3. **【源码级根因 / `(g)`】`state/borrowing` 仅做全局类型级借用，迫使 Round 7 三处手抄 `isStorageFree`**：
    - **实证绕写**：Round 7 在 `packages/genz/src/analysis/uniqueness/order/placement_observes.zx:337`、`placement/cross_arena.zx:313` 与 `placement_candidate.zx:306` 三处手写重复了完全相同的 `function isStorageFree(kinds: u8[], first: u32[], id: u32): bool`，绕开了既有共享辅助 `packages/genz/src/analysis/uniqueness/order/placement_storage_free.zx:14-25`（其余 6 处仍在导入）。
    - **实证根因（归类：已有能力的局部缺陷或未接通）**：
        - `packages/core/src/type_table/model.zx:23-32` 定义的 `Table` 含 8 个切片字段（`128B`）；
        - `packages/genz/src/analysis/functions/signature/parameters.zx:32-44` 仅在 `isParamMut([mask, s.i])` 时把参数降级为指针，非 `mut` 只读参数完全依赖 `state/borrowing/`；
        - `packages/genz/src/analysis/state/borrowing/select.zx:165-181` 仅输出全局类型级 `chosen: bool[]`，且硬限定 `target == Kind.Object`（排除 `Input = [Table, u32]` 等 `Kind.Tuple`）以及 `!constructed_any && !hard_escaped`（`entry_readonly`）或 `!frozen && !escaped`（`site_borrow`）。只要 `Table` 在全程序任意一处被构造或逃逸，所有只读辅助函数（包括 `placement_storage_free.zx`）就会全局丧失 `*const` 借用，在 `ReleaseSmall` 下触发重复 `128B` 按值拷贝；
        - 叠加 `packages/genz/src/analysis/lower_state/model.zx:77-87` 中 `PlacementState` 内嵌值拷贝开销，导致 `06b_funcs_done` 仍比 `w694` 慢约 `+193ms`（冷态 `5350ms` vs `5543ms`）。
4. **【环境参考】**：`.zig-cache` 合计约 `42.7G`（`compiler 23G` / `test 13G` / 根目录 `6.7G`），较 `07:05` `38.9G` 属构建正常波动；`DX-114` 尚未写入 `docs/todos_self_hosted.md`（因该文件当前正被活跃会话修改 `M`），按并发安全规则暂存于下方待合入。

## 2. 明确纠偏与止损指令（立即执行）

1. **Round 7 完成即止损收敛，严禁再滑入 Round 8/9 微调**：
    - 当前 Round 7 后台 `ReleaseFast` 构建已启动，**仅完成 Round 7 这一轮验证**（`zxc` → `zxc-bootstrap` → 冷态 `smoke_stage1.py`）。
    - **若 Round 7 `smoke_stage1 <= 12.00s` 且 `max_rss <= 275MB`**：立刻跑完 7/7 kit + 5/5 compiler/genz 测试、37/37 隔离基准、`audit_wave.py --diagnosis-gate --check-serve` 与 `check_repo_rules.py`，勾选 `DX-113` 为 `[x]`、合入下方 `DX-114`、**立即提交推送 `KIT-6B`**，不再继续为再挤 `100ms` 原地打转。
    - **若 Round 7 仍略超 `12.00s`（如 `12.01–12.15s`）**：不要再开 Round 8 逐点手抠，直接做一次**模块级二分拆分**（仅保留经 `ZXC_PROFILE=1` 证明净加速或零开销且带来真实基准收益的子改动；将导致 `06b_funcs_done` 净变慢的子项如 `cow_prelude` 或 `stack_arrays` 拆出延后），先提交通过 `smoke_stage1 <= 12.00s` 的稳定切片落袋，把剩余结构性性能差额交给 `DX-114` 专项解决；严禁削弱 `12.00s` 阈值或使用 `--allow-perf-regression`。
2. **合入 `DX-114` 至 `docs/todos_self_hosted.md`（置于 `DX-113` 之后，零新公开语法、零波次编号）**：
    - 待合入条目原文：
      `- [ ] \`DX-114\`：为 \`genz\` 补齐按函数参数维度的只读大结构体/元组 \`*const\` 借用，消除 \`Table\` 等跨模块 \`128B\` 按值拷贝与手工内联副本（零新公开语法、零新增生产 Zig；归类：**已有能力的局部缺陷或未接通**）：（1）**实证根因**：\`packages/core/src/type_table/model.zx:23-32\` 定义的 \`Table\` 占 \`128B\`；\`packages/genz/src/analysis/functions/signature/parameters.zx:32-44\` 仅对 \`isParamMut\` 参数发射指针，非 \`mut\` 只读参数完全依赖 \`packages/genz/src/analysis/state/borrowing/select.zx:165-181\` 的全局类型级 \`chosen: bool[]\`，且硬限定 \`target == Kind.Object\` 与全程序 \`!constructed_any && !hard_escaped\` / \`!frozen && !escaped\`。一旦 \`Table\` 在编译器任意位置被构造或逃逸，所有只读辅助函数（如 \`packages/genz/src/analysis/uniqueness/order/placement_storage_free.zx:14-25\`，\`Input = [Table, u32]\`）在 \`ReleaseSmall\` 下均退化为按值拷贝 \`128B\`，迫使 \`placement_observes.zx:337\`、\`cross_arena.zx:313\` 与 \`placement_candidate.zx:306\` 手写重复 3 份 \`isStorageFree\`；（2）**第一性原理改法**：在 \`state/borrowing/\` 或函数签名降低层增加按函数/按参数的局部只读 \`*const T\` 借用判定（确认形参不逃逸、不修改且为大结构体或含大结构体字段的 \`Kind.Tuple\`，不受其他函数构造/逃逸全局污染；同步核查缓存指纹与调用点传址），并排查 \`lower_state/model.zx:77-87\` \`PlacementState\` 高频按值传递成本；验收：移除 3 处重复 \`isStorageFree\` 统一复用 \`placement_storage_free.zx\`，同清单 \`06b_funcs_done\` 回落且 \`packages/compiler\`/\`test-midend-opt\`/\`smoke_stage1\` 全绿。`
