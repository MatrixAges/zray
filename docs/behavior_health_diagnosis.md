# 行为健康诊断

- **最新更新时间**：`2027-01-02 01:03`
- **当前状态**：**健康推进但有在途与测量脚本待收口问题（无需回退或止损）：会话 `b4409a1d` 已交付 `f32b36184`（`w734`，即时收口 `DX-145`）与 `9602eec39`（`w735`，收口 `DX-144`/`AR-25`/`AR-26`），现正执行 `plan-736.md`（`DX-142`）验证；本周期实证新增 `DX-146`（`smoke_stage1.py` 跨桶误分类）与 `DX-147`（在途 `DX-142` 重复实现、误报 `private function` 文案与 `declarations.rx` 双分支复制），并提醒关注 `release-small-mono` `emit` 慢爬坡**
- **目标会话**：`b4409a1d-1ea4-49b3-9059-4b9f2ec9195e`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`23:03 -> 01:03`）

1. **交付稳健，历史诊断已按期落地**：
    - `f32b36184`（`23:41`, `w734`）收口 `AR-6`（`AlignedSlice` 不相交下标证明）与 23:03 巡检指出的 `DX-145`（`clear_bound.zx` 复用 `core/expression_table/child.zx` 改严格 fail-closed），并落地 `DX-143` 前端分支不等式证明器与 `AR-25`/`AR-26` 规则（`PROD_ZIG = +0/-0`，`TEST_ZIG = +327/-0`）。
    - `9602eec39`（`00:29`, `w735`）收口 23:03 巡检指出的 `DX-144`（`render.zig` 与 `output.zig` 保真非 OOM 内部错误）、清零全仓 `13` 份纯转发 `.zx`（`AR-25`）与 `24` 份单 `<Call fn>` 假编排 RX（`AR-26`）（`PROD_ZIG = +23/-12`，`TEST_ZIG = +17/-0`，`bin = 16.25 MiB`），同时完成 `-Dgenerated-partitions=4` 评估（默认 `8 GiB` 下构建仅 `19s`、`bin = 17.98 MB`、`smoke = 12.36s / 305 MB`）。
    - 全部 `15` 个子代理均按用户最新要求（`docs/user_request.log:382`）使用 `Gemini Hydrogen (High)` + `inherit`，每批完成后已 `kill_all` 清理；无多余 `git worktree`，无残留 `--serve` 或孤儿构建进程，`.zig-cache` = **`6.5G`**（可用磁盘 `600Gi` / `34%` 已用）。
2. **源码级 `(g)` 与工具链实证问题（已直接写入 `docs/todos_self_hosted.md`）**：
    - **`DX-146`（`smoke_stage1.py` 跨桶误分类）**：`scripts/smoke_stage1.py:285-351`（`classify_wave_profile`）在第 `342` 行无条件优先匹配整段 `boot_text` 中的 `_PART_RE`，导致同时记录 `smoke_stage1[release-small-mono]=12.72s, 294MB` 与信息性 `-Dgenerated-partitions=4` 评估的 `wave-735.md` 被误归类进 `release-small-part`：既用 `294MB` 污染了 `part` 序列，又令 `mono` 序列缺失 `w735` 样本。下一轮 `smoke_stage1 --profile release-small-mono` 将对比到错误的旧基线。
    - **`DX-147`（在途 `DX-142` 重复实现 + 错误文案错配 + `declarations.rx` 复制）**：
        - `packages/compiler/src/zx/modules/source_signature/exported_functions.zx:110-146` 复制了 `packages/compiler/src/zx/analysis/analyzer/module/privates/check_name.zx:13-46`，导致具名 `export function` 命名违规仍报错 `"private function names starting with '$' are reserved"` / `"private function name cannot match default export function"` / `"duplicate private function name"`；且 `148-315` 行平行重写了 `privates/resolve_one.zx` + `check_signature.zx` 签名校验逻辑。
        - `packages/compiler/src/zx/modules/source_signature/declarations.rx`（`347L`）复制了 `11` 处 `<Call fn="initial" ... /><Return />`，并将 `default_return_type.is_not_zero` 分支（`L21-181`）与常规分支（`L183-346`）几乎整段复制（`exported_functions` 重复出现 4 次）。
3. **性能趋势观察（未越线，需复测确认）**：
    - `release-small-mono` `smoke_stage1` 墙钟从 `w731` 的 `12.21s`（`emit 8012ms`）升至 `w735` 的 `12.72s`（`emit 8452ms`，**`+440ms / +5.5%`**，而 `mods` 仅 `+7`），`15w_norm_low` 由 `+1.1%` 爬升至 **`+5.3%`**（距 `+8%` 报警线差 `2.7%`）；尤其 `w735` 净删 `37` 文件（`mods -2, fns -2`）`emit` 仍涨 `+251ms`。峰值 RSS 保持平稳（`292->293->293->293->294MB`）。
    - `-Dgenerated-partitions=4` 评估中默认 `8 GiB` 下构建仅 `19s`（比单分区 `4m5s` 快约 `12` 倍），但因缺少 `w725–w734` 连续记录，对比过期 `w664`/`w724` 基线触发了爬坡提示；本次维持 `release-small-mono` 不放宽阈值合规。

## 2. 纠偏与后续指令（供活跃会话在 `plan-736` 收口或紧随收尾执行）

1. **优先修复 `DX-146`（先于 `w736` 跑 `smoke_stage1` 验收）**：在 `scripts/smoke_stage1.py` 中优先从 `smoke_stage1[<profile>]` 显式标签识别归属桶（忽略信息性对照子句）并补 `scripts/test_repo_rules.py` 回归单测，确保 `w735` 准确落回 `release-small-mono` 桶且不污染 `release-small-part`，严禁放宽任何曲线阈值。
2. **收口 `DX-147`（建议随 `DX-142` 或晋升 `stage0` 后立即单批收口）**：将 `exported_functions.zx` 命名校验收敛回复用 `privates/check_name.zx`（加 `exported: bool` 区分 `"exported function"`/`"private function"` 错误文案），复用既有签名校验路径消除平行副本；并把 `declarations.rx` 的 `default_mut`/`signature` 差异汇聚后共用一套后续编排。提交时一并保留本次巡检写入 `docs/todos_self_hosted.md` 的 `DX-146`、`DX-147`。
3. **隔离复测 `emit` 慢爬坡**：`w736` 完成 `stage0` 晋升后，在空闲环境下对 `release-small-mono` 连跑 3 次 `smoke_stage1` 取中位数，确认 `emit`（`8012ms -> 8452ms`）是单次噪声还是 `w734`/`w735` 真实开销；若属实再单开性能排查，切勿混入功能开发波。同时如需日常切回 `-Dgenerated-partitions=4`，先拆分对比 `w664 -> w735` 期间代码增长与分区自身增量后再决定新基线。
