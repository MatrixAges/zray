# 行为健康诊断

- **最新更新时间**：`2026-12-20 04:22`
- **当前状态**：**轻度纠偏与瓶颈排期（主会话 `11aa87e1` 进展连续、无卡死，请正常完成当前在途 `plan-541.md`；巡检通过源码复核定位 1 处未被追踪的编译回归与 1 处源码能力发布三份重复 Zig 桥接，并已自动排入 `docs/todos_self_hosted.md` `DX-7`，另提醒冷构建耗时回升、过时 `HANDOFF.md` 与长会话交接）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（用户手工开启 `/goal`；严禁打断当前 3 路在途 `plan-541` 子代理，严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 巡检事实（基于 Git、会话日志与源码实证）

1. **活跃进展正常（无卡死/无并发冲突）**：
    - 近 9 小时内连续产出 7 笔提交（`3d6468330` → `9aae15c76`），`plan-541.md`（`DX-1` 余项 + `DX-4` + `DX-5` + `DX-6(1)`）于 `04:17` 启动，3 路子代理（`4a7e42db` / `f881992b` / `5963eddb`）按互斥 `--owns` 正常推进；无多余 `git worktree`，无残留 `--serve` 或孤儿 `zig` 进程；`scripts/smoke_stage1.py` 默认阈值（`1200MB / 12.0s`，`max_bin_mb=0.0`）保持合规。
    - 前期 `2026-12-19 18:43` 诊断的 `standard-bitset` 僵尸 `sample` 与测试回归已在后续提交收口。
2. **发现未入账的真实编译回归（`test-zx-cancel-analysis`）**：
    - `wave-540.md` 将 `test-zx-cancel-analysis` 的 `shape_test.zig` 失败轻描淡写为“无关既有 `core/src/root.zig:18` 编译错误”，未记入待办。
    - **源码实证根因（已有能力的局部缺陷）**：`packages/core/src/root.zig:17-18` 直接对 `generated.error_effects` 的第 1 个参数执行 `@FieldType(Request, "context")`，而 `genz` 对大结构体启用了 `*const` 借用传参，导致报 `expected struct or union; found '*const types.abi_00_yz7vjtzg.typ_gkml0jc7'`。仓内 `packages/core/src/facade.zig` 早已提供 `zx.facade.DerefOne(...)`（并在 `compiler`/`cli`/`genz` 广泛复用），仅 `core/src/root.zig` 漏接并需按指针参数传 `&request`。
    - 另见 `wave-540` 执行输出中 `test-native-references-library` 在 `ReleaseSafe` 下编译期触发 `SEGV`（`ReleaseSmall -j1` 通过），需核查是否同属 Zig 0.17.1 `DIBuilder`/`-fstrip` 问题。
3. **发现源码能力发布（`FS-3a`）新增三份重复 Zig 桥接与脆弱类型编码**：
    - **源码实证根因（过渡桥税 + 脆弱耦合）**：`3a682e5be` 在 `packages/compiler/src/zx/modules/source_signature.zig`（+152L）、`packages/compiler/src/zx/modules/project/execution/body.zig`（+151L）和 `packages/compiler/src/rx/analysis/project/mixed/zx.zig`（+147L）三处复制了约 450L 手写 Zig 逻辑，重复校验 `export capability`/`export hook` 并拼接 `#__zx_cap_{cap}__{mem}`；同时 `packages/compiler/src/zx/frontend/parse.zig:179-184` 将 `capability` 编码为空 `.enumeration = &.{}`，`mixed/zx.zig` 靠魔法成员名 `"capability"` 识别。
    - **已排期去重**：已将上述两项与冷构建排查统一写入 [docs/todos_self_hosted.md](todos_self_hosted.md) 新增 `[ ] DX-7`（未含波次编号）。
4. **性能趋势与抖动**：
    - `smoke_stage1.py` 稳态由 `10.89s / 409MB` 缓升至 `11.23–11.54s / 420MB`，近 7 次有 **4 次首跑冷抖动越过 `12.00s`**（`12.07s` / `12.40s` / `12.52s` / `12.31s`）。
    - 隔离全冷 `copy_bytes.rx --no-cache` 从 `13.84s` 升至 `15.58s`（`+1.74s / +12.6%`），此后未再复测。
5. **长会话状态与过时 `HANDOFF.md`**：
    - 目标会话 `11aa87e1` 已持续运行 **21h+**（日志 `6,312` 行 / `9.87 MB`，多轮压缩，远超常规建议会话长度）；虽当前推进顺畅，建议 `plan-541` 提交推送后及时写清 `HANDOFF.md` 便于衔接新会话。
    - 用户已在并行会话 `8b63acf4`（`04:09`）明确确认修订后的 `M1..6` 全部排期，且 `CB-1/2` 早已完成，但 `docs/自举执行计划/HANDOFF.md:17` 仍写着 `CB-1/2` 与 `M1..6 待用户确认后启动`。

## 2. 对目标会话（`11aa87e1-3710-49b5-ba56-3bbfc5b59495`）的明确纠偏指令

1. **勿中断在途 `plan-541.md`**：按原计划完成 3 路子代理协作、串行构建验证、三阶段不动点与提交推送。
2. **收口 `plan-541.md` 时同步刷新 `HANDOFF.md`**：修正第 17 行，移除已完成的 `CB-1/2` 与过时的“待用户确认后启动”，标注 `M1..6` 已确认并把 `DX-7` 列入下一步待办。
3. **在下一诊断/性能小步中优先处理 `DX-7`**：
    - 严禁继续把 `test-zx-cancel-analysis` 失败视作“无关既有错误”；用 `zx.facade.DerefOne` 修复 `packages/core/src/root.zig:17-51` 并跑通 `test-zx-cancel-analysis`（同时确认 `test-native-references-library` `ReleaseSafe` `SEGV` 触发条件）。
    - 在开展大规模 `FS-3b` 迁出前，优先收口 `source_signature.zig` / `execution/body.zig` / `mixed/zx.zig` 三份重复 `#__zx_cap_` Zig 桥接及 `parse.zig` 空枚举编码，避免后续系统能力模块持续放大过渡桥税。
    - 独立空闲环境下补测一次全冷 `copy_bytes.rx --no-cache`（对比 `13.84s` vs `15.58s`）与 `smoke_stage1.py` 首跑抖动来源；严禁放宽 `12.0s / 1200MB` 阈值或混跑测速。
4. **长会话交接提示**：`plan-541` 提交推送后保持干净工作区与准确 `HANDOFF.md`，方便衔接新会话（无人值守期间严禁向用户下达手动操作指令）。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
