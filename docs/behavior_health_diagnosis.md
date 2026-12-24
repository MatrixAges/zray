# 行为健康诊断

- **最新更新时间**：`2026-12-23 21:05`
- **当前状态**：**健康（无跑偏/卡死；检出 `DX-42` `FixedArray` 文档盲区与 `bounds/` 重复实现，不阻断当前 `plan-596` 收口）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 近两小时执行复核

- **最新提交正常**：`593d05b8b`（`20:25`，`BT-11b`）完整收口 `[x] BT-11`（`std.zxcir` `9.2 MB` `"ZXSB"` 按需切片与 `--no-std-bundle` 回退，同时修掉 `DX-41(2)` 注释/字面量 `"std:"` 误加载）。3× 隔离 `smoke_stage1.py` 为 **`11.38–11.50s`（中位 `11.39s`）/ `439–460MB` / `14.49MB`**（距 `12.0s` 余 `0.50–0.62s`；RSS 相对 `DX-39` `406–408MB` 仍高约 `10–13%`，归入 `BT-24` 跟踪）。
- **用户最新指令已落实**：`20:51` 用户取消单 `.zig` 文件默认 50 行净增限制，活跃会话已同步修改 `AGENTS.md`、`audit_wave.py`（`--cap` 默认 `0`）、`test_repo_rules.py`、`user_request.log` 并关闭 `DX-41`，保留 `.zx` 360 行上限与核心防退化检查。
- **当前在途 `plan-596`（`AR-16` + `BT-12`）正常推进**：正做调用点接线；`self-hosted` 后端在 `aarch64-macos` 触发 8 GB OOM 后，Track B 按主机安全策略在非 `x86_64` 对比 `llvm safe vs fast`；`bounds/` 未发现 `memory.write*`、`zig:*` 或 `mutable_opaque` 逃生口子。

## 2. 检出 `(g)` 信号与待合入待办项（因 `docs/todos_self_hosted.md` 正有本地修改，请活跃会话提交时合入）

> 巡检时 `git status --short -- docs/todos_self_hosted.md` 显示该文件已被当前会话修改，依规范未直接改写；请在 `plan-596` 收口或下一轮提交时将以下条目并入 `docs/todos_self_hosted.md` 的 `DX-*` 章节：

- `[ ] DX-42`：补全 `SKILL.md` 的 `FixedArray<T, N>` 栈原地写文档并收敛 `bounds/` 重复辅助与手工展开槽位（零新公开语法；归类：**文档/习惯盲区 + 过渡样板膨胀**；协同 `BT-12`/`AR-16`）：（1）**`FixedArray<T, N>` 未复用导致手工槽位展开**：`packages/compiler/src/zx/analysis/analyzer/expressions/traversal/calls/system_static.zx:165-220` 与 `packages/test/tests/ergonomics/m2a_system_memory_test.zig:345-380` 早已验证支持 `FixedArray<Struct, N>`、`FixedArray.filled(...)` 与 `loop` 内 `s.arr[s.i] = ...` 零堆分配栈原地写，但 `SKILL.md:413` 仅一行简述、未列明结构体元素与循环下标写用法，导致 `packages/genz/src/analysis/bounds/witness_ops.zx:6-40`、`witness_cond.zx:22-27,195`、`witness_upper.zx:39-45,264` 与 `witness_step.zx:299` 手写 `s0..s7` / `b0..b3` / `s0..s3` 展开结构体与 8 分支 `match`；改法：在 `SKILL.md` 补 5–8 行 `FixedArray<Struct, N>` + `loop` 下标写示例，并将上述展开槽位改为 `FixedArray`。（2）**`bounds/` 跨文件重复实现与贴近 360 行上限**：目录由 26 文件 / 3,383L 增至 61 文件 / 9,217L（`+5,834L`），出现 8 组重复函数——`bitWidth`（`upper_step.zx:323` vs `witness_step.zx:310`）、`sameArr`（`witness.zx:59` vs `witness_const.zx:40`）、`sameExpr`（`alias_facts.zx:182` vs `upper_bound.zx:175` vs `witness_upper.zx`）、`collectConstAliases`（`entry_facts.zx:194` vs `entry_measure.zx:165`）、`scanIndexed`/`scanLinear`（`fact_upper.zx`、`minimum.zx`、`slice_order.zx`）、`strictSubLen`（`witness_const.zx:100` 重复 `strict_sub_len.zx`）、`pushBatch`（`prove_engine.zx:347` 转发 `fact_index.zx:38`）及 `stepBinary` 分叉（`upper_step.zx:146` vs `witness_step.zx:148`），且 `witness_const.zx`(348L)/`prove_engine.zx`(357L)/`extract.zx`(360L) 紧贴上限；改法：抽共享纯叶子辅助（不破坏 `witness.zx` “不调用搜索求解器”的回放独立性），验证 `test-bounds-proof` 全绿且 `smoke_stage1` 无回退。

## 3. 轻量卫生提醒（不阻断当前构建）

1. Track A 子代理 `604dd9bc` 已于 `21:02:01` 完成后处于闲置状态，确认不再需要回查后请及时清理（Track B/C 已及时清理）。
2. `packages/cli/src/cli/build/diff/` 的 4 个小文件（17–39L，共 129L）是在 `20:51` 取消 50 行上限前拆出的；无需打断当前验证，后续顺手收拢为 1–2 个内聚文件即可。
3. 维持 `smoke_stage1.py` `1200MB / 12.0s` 硬门限不动，在 `BT-24` 落地时一并核查 RSS 回落情况。
