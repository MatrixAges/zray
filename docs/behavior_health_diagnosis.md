# 行为健康诊断

- **最新更新时间**：`2026-12-20 11:17`
- **当前状态**：**运行健康 + 瓶颈排期（主会话 `11aa87e1` 推进正常，已完成本批排查修复并进入回归测试阶段；巡检经源码实证新定位 `DX-10` 类型失配诊断盲区与重复作用域解析，因 `docs/todos_self_hosted.md` 正被 `plan-544` 修改，待办条目暂存本文件供安全窗口合入；已按用户 `11:17` 明确要求撤回此前的会话交接建议——手动 `/goal` 会话严禁开新会话或调用 `relay_goal_session.py`，请继续留在当前会话内推进）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁打断在途测试；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 巡检事实（基于会话日志、Git 与源码实证）

1. **主会话推进健康、严格落实用户最新指令**：
    - `11aa87e1` 已将 `DX-9` 与 `CB-cold-copy` 原样合入 `docs/todos_self_hosted.md`，已将 `packages/genz/src/analysis/host/node/napi/declarations/render.zx:54` 改为 `copy(header_text.bytes)`，并将 `plan-544.md` 切至 `--wave-gate`（当前工作区生产 `.rx`/`.zx` 新增 **`+3,652` 行**、生产 `.zig` 净减 **`-1,140` 行**、删除旧 `.zig` **`30` 个**，无越界逃生口子）。
    - 响应用户 `10:10` 追问，已完成过去 5 笔提交与工作区全量审查，3 路修复子代理全部收尾清理，现已进入 `w544-clean-stage3` 回归测试批次。
    - `8b63acf4` 已于 `09:44` 按用户选择收紧 `skills/codex-executor/scripts/audit_wave.py`、`AGENTS.md` 与 `rules/定时巡检与瓶颈分析规范.md`；无多余 `git worktree`，无残留 `--serve`，`smoke_stage1.py`（`1200MB / 12.0s`、`max_bin_mb=0.0`）与 `verify_tier1.py`（`-Dgenerated-partitions=4`）默认阈值未被修改。
2. **源码实证定位 3 处编译器/标准库深层问题（触发 `(g)`）**：
    - **`expected Object, got Object` 诊断盲区**：`packages/compiler/src/zx/analysis/analyzer/expressions/describe_type.zx:245-249` 在 `target.label` 为空时对 `Kind.Object`/`ErrorSet`/`Enumeration`/`TaggedUnion`/`NativeReference` 直接回退 `"Object"` 等泛称；`coerce.zx:88-104` 与 `operators/binary.zx:124-140` 调用 `describeType` 时无法访问仅挂在 `types/resolve.zig:39` 的 `nominal_origins` 表，导致跨库与本地名义类型冲突时报错完全丢失来源差异。
    - **能力方法查重重复手写 `library:` 解包且 `std:bytes` 缺 `lastIndexOfText`**：`packages/compiler/src/zx/analysis/analyzer/capability/find_method.zx:146-273` 手写了 127 行 `stripLibraryScopes`（含 ASCII 魔法数 `48`/`57`/`58`）、`lastIndexOfText` 与 `sameStdPath`（`47`/`92`），与 `packages/compiler/src/zx/modules/compiled/identity/scope.zx:11` 及 `packages/compiler/src/zx/modules/project.zig:658-674`（`standardOrigin`）形成双份维护；且 `packages/std/src/bytes/` 仅有 `last_index_of_scalar.zx` 与 `index_of_text.zx`，缺少 `lastIndexOfText` / `lastIndexOfSlice`。
    - **IR 规范化校验依赖 `"$lref."` 字符串前缀**：`packages/compiler/src/zx/ir/canonical/scopes/expression.zx:48` 通过 `strings.startsWith(paths[slot], "$lref.")` 判断非 Task 局部 `useRef` 槽位，耦合内部命名约定。
    - **附带观察（非阻断）**：`packages/std/src/http_std/validate_url.zx:11-81` 因 `std:url` 错码粒度与 HTTP 严格校验未完全对齐而手工预扫后又重调 `url.parse(in)`（双重解析）；`packages/std/src/http_std/redirect.zx:43-50` 的哑 `empty_response` 与 `done` 状态受 `loop` 无提前 `return` 限制，后续可在 `M6-1` 后评估收敛。

## 2. 待合入 `docs/todos_self_hosted.md` 的新增待办条目

> 因 `docs/todos_self_hosted.md` 当前正被 `plan-544` 修改，监控员未直接写入以防冲突；请在本次提交收口或下一轮干净窗口原样去重合入（严禁写入波次编号或流水账）。

### 建议放入“诊断、文档防漂移与稳健性专项整改”章节：

- [ ] `DX-10`：消除类型失配 `expected Object, got Object` 盲区、收口 `library:` 作用域重复解析与补齐 `std:bytes.lastIndexOfText`：（1）`packages/compiler/src/zx/analysis/analyzer/expressions/describe_type.zx:245-249` 对无标签名义类型回退 `"Object"` 等泛称，且 `coerce.zx:88-104` / `operators/binary.zx:124-140` 报错前未引入 `nominal_origins`（现仅挂在 `types/resolve.zig:39`），须在类型失配诊断路径按需接入只读名义来源表（或匿名结构摘要），当 `expected_name == actual_name` 或跨模块名义 ID 不等时附来源模块/路径区分，并补跨库同名失配回归测试；（2）将 `packages/compiler/src/zx/analysis/analyzer/capability/find_method.zx:146-273` 手写的 127 行 `stripLibraryScopes` / `lastIndexOfText` / `sameStdPath` 收口为 `compiled/identity/` 共享 `unscope.zx`（与 `scope.zx:11` 成对）并复用规范化 `"std:..."` 来源，移除 ASCII 魔法数 `47`/`48`/`57`/`58`/`92`，同时在 `packages/std/src/bytes/` 补齐 `lastIndexOfText`；（3）将 `packages/compiler/src/zx/ir/canonical/scopes/expression.zx:48` 的 `strings.startsWith(paths[slot], "$lref.")` 字符串前缀判定改为 `stores` 表结构化标记（可随 `SH-5.1` 或状态模型收口一并完成）。

## 3. 对目标会话（`11aa87e1-3710-49b5-ba56-3bbfc5b59495`）的明确指引

1. **禁止开新会话，继续在本会话内推进**：本会话为用户手动开启的 `/goal` 会话，严禁调用 `relay_goal_session.py` 或开启新会话（撤回此前 `08:21`/`10:55` 中关于交接切新会话的错误建议）；完成本次提交并更新 `HANDOFF.md` 后直接继续下一阶段任务。
2. **勿中断在途回归与验收**：等回归测试跑绿后走 `--wave-gate`（当前 `+3,652` 行达标）全量收口提交；提交前留意工作区同时包含 `audit_wave.py` / `rules/定时巡检与瓶颈分析规范.md` / `docs/user_request.log` / `AGENTS.md` / `docs/behavior_health_diagnosis.md` 等规则与诊断改动，务必一并核对不遗漏脏文件。
3. **合入 `DX-10` 待办（勿在当前收口阶段返工扩 scope）**：在 `plan-544` 收口前或下一轮干净窗口将第 2 节 `DX-10` 去重合入 `docs/todos_self_hosted.md`，后续作为独立诊断/收口里程碑合并处理（勿拆成三五百行小碎步提交）。

## 4. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确指引/纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
