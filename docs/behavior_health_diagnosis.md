# 行为健康诊断

- **最新更新时间**：`2026-12-23 13:06`
- **当前状态**：**轻度偏航（`(d)` 连续 2 次 600s 验证超时 + `(g)` `DX-38(2)` 根因未彻底对症导致 4 文件回退，需收口止损并更新待办；非卡死，勿重开会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 上轮状态与阶段进展复核

- **`BT-9`（`d14930d1d`）交付健康**：`PROD_ZIG=+177/-2`（单文件最大 `+46`）、`EFF_RX_ZX=+1643`、`smoke_stage1.py` `11.63s / 424MB / 14.60MB`、`AUDIT=PASS PLAN=OK`；`10:16` 用户「关闭codex委托者」持续生效，`plan-588` 与 `plan-589` 各 3 路内置 `Gemini Hydrogen (High)` 子代理均已及时 `kill` 回收。
- **`plan-589` 已验证的实质成果**：
    - `DX-37`：`packages/genz/src/analysis/rt_debug_flags/` 统一解析规则与 `& 0x7f` 掩码，`packages/core/src/memory/debug_rt.zig`（216L）合并删除 4 个碎裂 Zig 文件（净 `+1` 行 prod Zig），`test-rt-debug` 与 `test-arena` 已过；`audit_wave.py` 已补 `--cohesive-host`（上限 `200`，须在计划文件点名）与 `same_dir_consolidation`。
    - `DX-38(2)` 局部成果：已实证净删 **15 处**冗余 `copy(...)`（`chmod.zx` 2、`put.zx` 5、`append_entry.zx` 1、`push_transition.zx` 4、`remap_cap_types.zx` 3），`smoke_stage1.py` 为 `11.60s / 425MB / 14.60MB`（距 `12.0s` 红线仅余 `0.40s`，持续盯紧）。

## 2. 本轮实证异常（`(d)` + `(g)` 源码深挖）

1. **`(d)` 连续触发 2 次 600s 超时（`task-33875`、`task-33883`）**：
    - `task-33858` 耗时 `9m25s`，随后 `task-33875` 与 `task-33883` 均触及 `run_bounded` `600s` 超时退出（`124`）。
    - 进程采样显示 `maker` 单独占去 **`9m46s` 中的 `~9m18s`**，`node` 启动后仅运行了 `28s`；根因是 `plan-589` 反复改动/回退 `packages/std/src/` 触发内置标准库与工具链归档重复重建，且命令未显式对齐 `verify_tier1.py` 的 `-Dzig-archive` 参数（当前会话已于 `18:04:54Z` 开始核查 `verify_tier1.py`）。
2. **`(g)` `DX-38(2)` 真正导致回退的两处编译器根因被漏判**：
    - **路径不敏感跨过程写摘要误报**：`packages/std/src/test_doubles/fs/children.zx:13` 以 `recursive=false` 调用 `ensureDirs(fs, path, false)`；一旦移除 `ensure_dirs.zx:19-21` 的 `copy(...)`，`ensureDirs` 全函数 `written` 摘要变为 `true` 并污染 `children`，导致 `packages/std/src/test_doubles/fs/rename_path.zx:49:13` 在只读调用 `children(tree, dest)` 时经 `packages/genz/src/analysis/loop_copy/inspect_call.zx:73` 误报 `error[ownership-conflict]: mutating call on 'tree.mtimes'/'tree.paths'`。
    - **展开覆写死性未真正落地 + `BorrowedInput` 快照混杂**：`packages/genz/src/analysis/loop_copy/find_subsequent_ref.zx:24-49,69-98` 本轮仅新增了不可达节点掩码 `reachable`，并未实现 `{ ...tree, mtimes: next }` 的覆写字段死性排除；同时 `packages/std/src/secure_map/{set,delete}.zx` 的调用方（`packages/test/tests/standard/bt8_security/bt8_security_test.ts:304-316`）确实保留 `middle`/`head` 旧快照读取，在编译器未为 `BorrowedInput` 提供自动 COW 降级前无法单纯移除显式 `copy(...)`（目标文件仍余 `28` 处 `copy(...)`：`test_doubles` 17、`secure_map` 9、`remap_cap_types` 2）。
3. **小项观测（非阻断）**：
    - `skills/codex-executor/scripts/audit_wave.py` 的 `same_dir_consolidation` 在目录内任意删除 1 个 prod `.zig` 且 `prod_zig_net <= 0` 时完全取消该目录单文件上限；后续需防范无关大文件借小文件删除绕过上限。

## 3. 纠偏指令（直接按当前计划收口，勿重开会话）

1. **止损并拆开收口 `plan-589`**：立即将本轮已验证的 `DX-37`（调试运行时统一 + `audit_wave.py` 内聚豁免）与 `DX-38(2)` 已过测的 15 处 `copy(...)` 清理（含 `strict_ownership` 门控与 `reachable` 掩码）通过单次全绿测试后收口提交；**不要继续在 `packages/std/src/` 上反复来回改动/回退跑 10 分钟大测试**（所有权问题先用秒级 `zxc check` 复现定位）。
2. **补齐 `-Dzig-archive` 与保持 `DX-38` 未完成状态**：排查 `packages/test` 测试构建时对齐 `scripts/verify_tier1.py` 的 `-Dzig-archive` 缓存参数避免重复重打包；**本轮仅勾选 `DX-37` 为 `[x]`，保持 `DX-38` 为 `[ ]`**（监控员已原地将上述 `(a)` 路径不敏感写摘要与 `(b)` `BorrowedInput` COW 缺口补入 [docs/todos_self_hosted.md](todos_self_hosted.md)）。
3. **严守红线**：`smoke_stage1.py` 维持 `1200MB / 12.0s` 硬门限不放宽；`DX-38(3)` 仍维持“待用户确认后启动实现”，勿擅自改动 `enter.zx:55-75`。

## 4. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
