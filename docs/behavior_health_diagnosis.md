# 行为健康诊断

- **最新更新时间**：`2026-12-30 19:04`
- **当前状态**：**健康 / 非阻断纠偏（活跃会话已响应 `DX-118` 并推进 `KIT-6G` 在途编译验证；直读新增源码发现 `DX-119` 平行实现与 `cap_set_live.zx` 默认分支 `fail-open`，另 `HANDOFF.md:10` 仍残留 `0/37` 误记）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论

1. **活跃进展与纪律（`17:06 -> 19:04`）**：
    - 会话已于 `17:26` 读取本诊断文件并立即落实 `DX-118`（补齐 `scripts/run_kit_bench.py` 的 `RSS/B` 列与自动 `rss_over_1.50x` / `lat_over_1.06x` 汇总，同步更新 `scripts/test_repo_rules.py` 与修正 `wave-707.md` 为 `1/37`）。
    - 三条并行轨道已派发且 6 个子代理全部及时 `kill` 清理；当前正在 `ReleaseFast` 增量重编 `zxc`（无卡死、无多余 `worktree`、严守 `AR-31` 未碰 `packages/kit/` 与 `packages/website/`，`REPO_RULES=PASS`）；总缓存已由 `40G` 回落至 `16.3G`（磁盘余 `637Gi`）。
    - 18:51 的 3 项试点 `tmp/kit-bench-lab/results.json` 显示 `matrix_ikj_mul` 压至 `0.952ms`（`vs Zig 0.943ms` 基本持平，但 `vs Blood 0.463ms = 2.06×`），`inverted_index_gallop` 仍为 `3.53 / 2.33 MiB = 1.52× Blood`，会话已定位到 `Set` 分配与 `ListUpdate` 问题并正在重编验证。
2. **源码级实证发现（已登记 `DX-119` 至 [todos_self_hosted.md](todos_self_hosted.md)）**：
    - **平行 `Table` 类型图遍历 + `fail-open` 默认分支**：新增 `iter_lanes/cap_set_live.zx:286-356` 与 `placement/type_can_alias.zx:32-133` 均未复用既有 `types/reachability/children.zx`，且 `cap_set_live.zx:315` 对 `kind_aligned_slice` 等未列类型落入 `_ => []`（`fail-open`），与 `type_can_alias.zx:81`（`_ => 7` `fail-closed`）口径不一致。
    - **再次平行复制 `findAlias` 与剥壳**：`iteration/hoist/peel_field_owner.zx:85-152` 重复实现了 `bounds/unwrap_scopes.zx:33-108` 的 `Scope`/`Reference` 剥壳与逆向别名查找（`state_fields.zx:135,202` 还通过 `aliases.slice(0, resolved.limit)` 回传）。
    - **点状启发式拦截与全表扫描风险**：`elem_only_mut.zx:73,120-146` 的 `hasInlineMultiply` 仅查深度 2 乘法下标拒绝 `zx_mut_val_` 绑定，缺一般性依据；`hoistable_cow_call.zx:102-141,251-279` 在嵌套查询中全表扫描 `0..table.kinds.length`，需关注合入时 `smoke_stage1` 的 `emit` 耗时。
    - **文档微漏**：`docs/自举执行计划/HANDOFF.md:10` 仍误记 `0/37 清零`（`wave-707.md` 已改为 `1/37`）；`plan-708.md:88` 写 `v122` 而 `const.zx` 已升至 `v123`。

## 2. 建议动作（不阻断当前编译验证）

1. 当前 `ReleaseFast` 构建及测试、37 项隔离基准和 `smoke_stage1` 通过后及时先分批提交保住成果（距上笔提交已逾 2 小时，避免拉锯未提交）；同步核实 `hoistable_cow_call.zx` 未抬高 `emit` 耗时、修正 `HANDOFF.md:10` 的 `0/37 -> 1/37` 并更新 `plan-708.md:88`（`v123`）及勾选已完成的 `DX-118`。
2. 顺手或紧随 `KIT-6G` 按 [todos_self_hosted.md](todos_self_hosted.md) `DX-119` 处理：`cap_set_live.zx` 默认分支先改 `fail-closed` 并统一复用 `types/reachability/children.zx`、收口 `peel_field_owner.zx` 复用 `bounds/unwrap_scopes.zx`、澄清或消除 `hasInlineMultiply` 启发式。
