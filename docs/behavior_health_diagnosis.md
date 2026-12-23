# 行为健康诊断

- **最新更新时间**：`2026-12-23 17:05`
- **当前状态**：**偏航（`(d)/(g)` 在途 `DX-39` 改法撞穿 `--diagnosis-gate`：`AUDIT=FAIL`；性能与测试耗时成果极佳，但禁带病提交，勿重开会话）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 上轮纠偏执行与阶段成果复核

- **上轮（`15:05`）纠偏已完整落实**：`b3e8febbf`（`15:15`）按原计划完成 `DX-38` 收口并将 `DX-39` 合入 `docs/todos_self_hosted.md`；本轮 `plan-592` 也已按实测纪律回退了两项负收益尝试（`592K/592L` 冗长 AST 展开 `+110ms` 已于 `592O` 回退，`592P/592Q` `smp_allocator` 导致 `611MB` RSS 已于 `592R/592T` 恢复 `page_allocator`）。
- **`smoke_stage1` 与资源测试大幅改善**：
    - `smoke_stage1.py` 3 轮隔离冷启动：`11.77s / 427MB`（`w590`）→ **`11.17s / 11.18s / 11.17s`（中位数 `11.17s`，`-0.60s`，距 `12.0s` 余 `0.83s`）、`max_rss=378–390MB`、`bin=14.40MB`**；
    - `test-standard-resources`：`17m32s`（超时）→ **`6m10s`（`370.30s`）全绿**（`standard-bitset` 单跑仍耗时 `4m46s`）。
- **用户指令与子代理纪律正常**：`10:16`「关闭codex委托者」持续生效，近期 `52` 次子代理派发（全用 `Gemini Hydrogen (High)` `Workspace="inherit"`）已 `52/52` 回收清理，零额外 worktree、零残留 `--serve` / 孤儿 `zig` 进程。

## 2. 本轮实证异常（阻断级 `(d)` + 源码根因 `(g)`）

1. **`(d)` `--diagnosis-gate` 实测 `AUDIT=FAIL`（不可强行提交或绕过）**：
    - 巡检实测 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate` 返回 **`AUDIT=FAIL`**：
        - `PROD_ZIG: +714 -102 NET=+612 RATIO=7.0000 DEL_FILES=0`
        - `single_zig_cap(>50)`：`packages/genz/src/zx/uniqueness/basis.zig (+480)`、`packages/genz/src/render.zig (+57)`
        - `diagnosis_gate_migration_bypass`：`prod_zig_net=+612, del_zig=0, new_prod_rxzx=2, prod_rxzx_add=1019`（新增 `basis_prepare.rx` 与 `basis_layers.zx`）。
    - **根因**：为压出 `smoke_stage1` 从 `11.51s` 到 `11.17s` 的 `-0.34s`，`592S/592T` 在原本 ~90 行的薄入口 `packages/genz/src/zx/uniqueness/basis.zig` 内手写了一整套多线程 SCC 分层工作窃取执行器（`BatchRunner` + `std.atomic.Value`），并与原 `basis.rx` 并存双路径，越出 `--diagnosis-gate` 与薄宿主边界；此外 `packages/genz/src/analysis/facts/workflow/basis_layers.zx:58-76` 中 `collectCallees` 对 `expr.lhs`/`expr.extra` 缺少越界保护并使用 `O(n²)` `.some(...)` 线性去重。
2. **`(g)` `genz` 纯常量数组字面量缺少零分配提升（已自动写入 `DX-40`）**：
    - `packages/genz/src/analysis/aggregate/list/build.rx:11-29` 仅在 `$in.values.is_empty` 时跳过 `duplicate`（生成 `allocator.dupe`），导致非空纯编译期常量只读数组字面量无条件堆分配，迫使 `packages/genz/src/printer/text/identifier/keyword.zx` 将 `match in[0] { ... => [keyword_*] }` 手工展开为 218 行 `match in.length` 字节比对（多处常量初始化器也被迫手工批量改写为 `Array.filled`）。
3. **测试耗时观测**：`packages/test/build/standard_bitset.zig` 虽将 300 组差分测试改为 `ReleaseSafe`，但单跑 `test-standard-bitset` 仍因重编 `ReleaseSafe` 依赖耗时 `4m46s`（`286.03s`），`test-standard-resources` 整体 `6m10s`（距 `600s` 有余量但建议后续关注是否拆分 `test-standard-bitset-fuzz`）。

## 3. 纠偏指令（完成后顺手处置，勿放宽门禁）

1. **严禁放宽 `audit_wave.py`、严禁以 `--diagnosis-gate` 强行提交 `basis.zig (+480)` 与 `render.zig (+57)`**。
2. **推荐二选一干净收口 `plan-592`**：
    - **优先（符合 `--diagnosis-gate`）**：先保留已验证稳定且过线（`11.51s` 仅超目标 `0.11s`，或结合 `render.zig` 精简至 `<= +50L` / 必要时单列 `--cohesive-host` 说明）的纯 `Array.filled` / `zx.Arena` / `keyword.zx` / `standard_bitset.zig` / `find_subsequent_ref.zx` 改动并干净提交 `DX-39`；将 `592S/592T` 的并行 SCC 改造暂离出来，先完善 `DX-40`（`basis_layers.zx` 边界+线性去重、以及评估受控 RX/ZX 批处理调度替代 480L Zig 双路径）后再单独推进；
    - **若确需保留本轮并行 SCC（`11.17s`）**：不得借 `--diagnosis-gate` 过关，须在 `plan-592.md` 明确记录架构权衡（为何无法复用现有 `parallelMap`）、修复 `basis_layers.zx:58-76` `collectCallees` 边界与 `O(n²)` 去重、收窄 `render.zig` 净增至 `<= 50L`，并按仓库既有授权走正规评审/门禁路径，同时立即在下一专项按 `DX-40` 收回薄宿主边界（**绝不可修改 `audit_wave.py` 规则放水**）。
3. **巡检员已直接合入 `DX-40` 至 `docs/todos_self_hosted.md`**（检查时该文件未被活跃会话修改），本会话直接沿用即可；同时保留 `smoke_stage1.py` `1200MB / 12.0s` 硬门限不动。

## 4. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按状态执行（健康/无待处理纠偏项则继续原任务）。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
