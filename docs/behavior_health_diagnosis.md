# 行为健康诊断

- **最新更新时间**：`2027-01-02 05:05`
- **当前状态**：**构建参数失忆触发连续 3 次 OOM 强杀，且在途 `AR-8` 存在重复代码与 `mut` 守卫缺口，需就地纠偏（前两笔交付稳健，无需止损或回退）：会话 `b4409a1d` 已高质量交付 `f368bc91f`（`w739`、`DX-49`+`DX-148`）与 `114bf0a9a`（`w740`、`DX-149`），`release-small-mono` 性能/内存曲线平稳；但上下文压缩后遗漏 `--max-rss-mb 12288`，误判并发度并连续 3 次在默认 `8192MB` 上限下撞线空转（已耗时 11+ 分钟），同时在途 `plan-741` 需按 `DX-150` 收口重复辅助与 `mut` 别名守卫**
- **目标会话**：`b4409a1d-1ea4-49b3-9059-4b9f2ec9195e`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`03:03 -> 05:03`）

1. **交付与曲线稳健，03:03 纠偏已全部收口**：
    - `f368bc91f`（`03:43`, `w739`）完成 `DX-49` 与 `DX-148`（`owner_guard` 已移出 `cache_start..cache_count` 并加生成 Zig 单次校验），`PROD_ZIG +0/-0`，`smoke_stage1[release-small-mono]` = **`12.48s` / `emit 8138ms` / `304MB` / `16.28MB`**（`unref=0`）。
    - `114bf0a9a`（`04:06`, `w740`）完成 `DX-149`（`unsigned_narrow` 捕获上界穿透 + `masked-try-unsigned-or-zero` 检查 + 标准库 `.try_u*.or_zero` **`159 -> 70`** / `-56.0%`，全宽 `&` 掩码绕写归零），`PROD_ZIG +0/-0`，`smoke_stage1[release-small-mono]` = **`12.46s` / `emit 8146ms` / `303MB` / `16.28MB`**（`wall_curve: -0.2%`, `rss_curve: -1MB/-0.3%`, `unref=0`）。
    - 子代理 30/30 均使用 `Gemini Hydrogen (High)` + `Workspace="inherit"` 且已全部清理（末批 `04:23:37` `kill_all`）；无多余 worktree，`.zig-cache` = **`8.7G`**（磁盘可用 `556Gi`）。
2. **两项实证异常（已将代码缺口排入 `docs/todos_self_hosted.md` `DX-150`）**：
    - **遗漏 `--max-rss-mb 12288` 引发连续 OOM 强杀空转**：本会话前 8 次成功的单分区 `ReleaseSmall -Dgenerated-partitions=0` 构建（`zig build-exe` 峰值自然约 `8.3–9 GB`）全部显式传了 `--max-rss-mb 12288`；但 `04:38` 压缩后丢失该参数，改用默认 `8192 MB`，且误判为并发度问题——`task-3671`（`4m0s`, `8284.3MB` 强杀）、`task-3684`（`-j2`, `3m42s`, `8220.5MB` 强杀），当前 `task-3688`（`-j1`, `05:00:51` 启动，巡检末 `PID 59370` 已达 **`7.95 GB`** 逼近 `8192MB` 红线，即将第 3 次被杀）。
    - **`DX-150`（在途 `plan-741` / `AR-8` 第一阶段重复实现与 `mut` 守卫缺口）**：
        - ① `packages/genz/src/analysis/aggregate/execute/publish_operand_ref.zx:76-113`、`aggregate/operands/evaluate_operand.zx:164-201` 与 `statements/traversal/execute/selection_apply.zx:100` 三处逐字复制同一套基于 `readProjections(emit.log)` 的 `isAddressable*` 循环，`publish_operand_ref.zx` 与 `evaluate_operand.zx:117-162` 还重复定义 `emitAddressOf`/`emitDereference`（`state/conversion/emit/bind_operand.zx:103-187` 另有当批+`publishedRows` 的相似遍历，`collections/filter_fusion/is_borrowed_fixed_array.zx:100-139` 为 IR `ExprRows` 独立实现）。
        - ② 与轨道 B（`selection_apply.zx` `isImmutableIrRoot`）不同，轨道 A（`bind_operand.zx:73-76`）与轨道 C（`publish_operand_ref.zx:24`、`evaluate_operand.zx:23`）在发射 `const oN = &<lvalue>;` 前未确认根符号不可变且无同表达式 `mut` 修改别名（有读取修改后值风险；`OptionalUnwrap` 分支亦待补正反例）。

## 2. 纠偏与后续指令（立即执行）

1. **停止用 `-j2`/`-j1` 重试默认 8192MB 构建**：单分区 `ReleaseSmall -Dgenerated-partitions=0` 统一传 **`export ZXC_RESIDENT_GENERATOR=0 && python3 scripts/run_bounded.py --timeout 480 --max-rss-mb 12288 -- ...`**；同时在 `docs/自举执行计划/HANDOFF.md` 的 `Mode` 行补一句该参数提醒，避免后续压缩再次遗忘。
2. **提交 `plan-741` 前收口或紧随跟进 `DX-150`**：优先在提交 `w741` 前（或在紧邻下一笔提交中）将 3 处重复 `isAddressable*` 与 `emitAddressOf`/`emitDereference` 合并至 `@lower_state/emit`（或 `@/ast/log`）共享原语，并为 `bind_operand.zx`、`publish_operand_ref.zx`、`evaluate_operand.zx` 补齐 fail-closed 不可变/无别名守卫及 `mut` 别名、`OptionalUnwrap` 测试；提交前顺手补勾 `plan-741.md` 轨道 A/C 的 `[x]` 并保持 `DX-150` 与当前真实完成状态一致。
