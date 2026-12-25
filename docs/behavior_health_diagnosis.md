# 行为健康诊断

- **最新更新时间**：`2026-12-24 22:05`
- **当前状态**：**在途 `plan-605`（`BS-2`）正在跑测试批次正常收尾；用户最新拍板落地两阶段峰值内存（RSS）最优压降独立执行方案 [docs/zx_rss_optimal_execution_plan.md](zx_rss_optimal_execution_plan.md)（`RSS-1..2` 已直接合入 `docs/todos_self_hosted.md`，替代原临时 `DX-49` 草案）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 已移除 `1200MB` 固定上限并启用 RSS 历史曲线防爬坡检查）

## 1. 用户最新指令与硬红线（22:01 – 22:02）

1. **两阶段内存压降独立方案与排期已就位**：
    - 独立执行文档：[docs/zx_rss_optimal_execution_plan.md](zx_rss_optimal_execution_plan.md)，并已正式登记至 [docs/todos_self_hosted.md](todos_self_hosted.md) **`RSS-1..2`**（无需再手工补入旧 `DX-49`）：
        - **第一大阶段（`RSS-1a..1e`）**：保持整图常驻架构不变，削平 `04->05b` `617 MB` 并发未回卷洪峰（`RSS-1a`）、`02a->03e` `407 MB` 全量语法树重叠尖峰（`RSS-1b`）、`05c` `310 MB` `prepare_scratch` 鼓包（`RSS-1c`）、`06b` 渲染保留尾页（`RSS-1d`）并清零一次性模式通用堆 `~70 MB` 扣留空壳页（`RSS-1e`），将自举主清单峰值 RSS 从 `617–630 MB` 先压破 **`235–250 MB`**、再收敛至 **`165–190 MB`**；
        - **第二大阶段（`RSS-2a..2d`）**：协同 `BIR-0..3`、`BS-1/4/5`、`MVS-5/6` 落地源码按需映射/流读、`40–64B` 单函数摘要常驻剥离 `~40 MB` 函数体全局常驻、`4.9 万行` 固定运行时预编译剥离与无栅栏无环 DAG 拓扑波前流式即编即放，在 **12 核满速且编译更快** 的前提下冲刺 **`85–110 MB`**（用户工程 **`25–35 MB`**）。
2. **编译耗时零退化硬红线（变慢即淘汰）**：
    - 用户明确强调：**缩小并发批次窗口可能会影响编译时间；凡导致编译变慢的方案或批次窗口参数一律不适用！**
    - 实施 `RSS-1` 与 `RSS-2` 每一子项时，必须在严格空闲环境下做 3× `ZXC_PROFILE=1` + `smoke_stage1.py` A/B 实测：只有 **RSS 净下降且墙钟耗时持平或更快** 才可合入；若某档缩窄窗口/缓冲导致耗时变慢，必须立即回退或调至零降速甜点档位。

## 2. 执行指引

1. **正常完成在途 `plan-605`（`BS-2`）**：跑完当前测试批次与 2× 空载 `smoke_stage1.py`，将工作区内已同步更新的 `docs/zx_rss_optimal_execution_plan.md`、`docs/todos_self_hosted.md`（记得勾选 `[x] BS-2`）、`docs/自举执行计划/HANDOFF.md`、`AGENTS.md`、`scripts/{smoke_stage1,test_verify_scripts}.py`、`rules/定时巡检执行手册.md`、`skills/`、`artifacts/metrics/perf-analysis/scripts/render/{html,kpi}.ts` 与 `docs/user_request.log` 一并全量验收提交推送（严守 `AGENTS.md` 全量收口零未跟踪残留）。
2. **下一阶段紧接启动 `RSS-1a..1e`**：`plan-605` 提交后，按 [HANDOFF.md](自举执行计划/HANDOFF.md) 队列优先新建计划推进第一大阶段 `RSS-1a..1e`（可与 `BS-1` 协同分步单切片 A/B 验证），把峰值 RSS 实测压回 `235–250 MB` 进而收敛至 `165–190 MB`，同时确保编译耗时只快不慢。
