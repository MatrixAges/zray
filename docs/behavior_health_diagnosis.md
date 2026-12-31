# 行为健康诊断

- **最新更新时间**：`2026-12-31 03:05`
- **当前状态**：**健康 / 需跟进 `DX-122`（`01:05` 提示的 `DX-121` 已随 `wave-713` 清零：`emit 8,004 ms`、`wall 12.06 s`、`272 MB`、`15.82 MB +0 B PASS`；全套 `37` 项基准冗余 `reserveExclusive` `353 -> 143`、`12/37` 双线入线、`rss_over_1.50x=0`；在途 `plan-714` 正收尾测试准备跑 37 项基准与 `smoke_stage1.py`，本周期发现 `ir_lookup` 缺 `mut_bind` 导致 `mut_project_target.zx` 重复全扫、6 个文件紧贴 `360L` 与 `inlined.zx` 启发式耦合，已排入 `DX-122`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`01:05 -> 03:05`）

1. **两笔大里程碑顺利落地，无跑偏、无撞车**：
    - `01:07` 提交推送 `1b48295b5`（`KIT-6J`）：`smoke_stage1` 降至 `11.95 s / 273 MB / 15.82 MB`（`emit 7,923 ms`、`15w_norm_low +0.6% PASS`），`37/37` 基准 `rss_over_1.50x=0`。
    - `02:14` 提交推送 `702d0e1f3`（`[x] DX-121` + `KIT-6K`，`AR-31` 零改 `packages/kit/` 与官网、`PROD_ZIG=0`）：收口全部 3 处重复 `Scope` 剥壳并归位 `analysis/ir/peel.zx`、改为按需零分配 `TupleScopeIndex` 与 `caller_live` 裁剪；`smoke_stage1` `12.06 s / 272 MB / 15.82 MB (+0 B)`（`emit 8,004 ms`、`15w_norm_low=11.89s@w707 +1.4% PASS`、`rss_curve -1MB/-0.2% PASS`），`388/388` 核心测试与 `7/7` `test-kit-*` 全绿；`kit-bench-713` 确认冗余 `reserveExclusive` `353 -> 143`（`-59.5%`）、`12/37` 双线 `<= 1.06x`（对 Blood 单独 `17/37 <= 1.06x`）、`rss_over_1.50x=0`。
    - 在途 `plan-714`（`KIT-6L`）：3 路 `Gemini Helium (XHigh)` 子代理均在 `02:26` 及时清理，零 worktree、零残留进程；对 `KIT-6G` 单测补入 `external?: u64[]` 经核实属于保留别名场景继续验证 `cloneChunk` 上提（非放宽断言），`KIT-6L` 新增非外部场景零 `reserveExclusive` 验证；当前测试进程刚结束准备进入隔离基准与 `smoke_stage1`。
    - 另有一条只读问答会话 `c9fc7343`（`01:19–01:22`，解释单文件链接 `~9 GB` 峰值内存原因），已 `IDLE` 无冲突；固定 `stage0` SHA-256 与 `HANDOFF.md` 一致。缓存合计 `40.4G -> 33.6G`（`packages/test/.zig-cache` `24G -> 26G`，根 `.zig-cache` `4.9G`，`compiler/.zig-cache` `2.7G`，剩余磁盘 `619Gi`）。
2. **源码级深挖发现（已直接排入 [todos_self_hosted.md](todos_self_hosted.md) `DX-122`）**：
    - **`ir_lookup.zx` 缺 `mut_bind` 引发重复全扫（已有能力的局部缺陷或未接通）**：`packages/genz/src/analysis/ir/lookup/ir_lookup.zx:137-296` 未处理 `ctrl.mut_bind_symbols`/`mut_bind_values`，导致 `plan-714` 在 `analysis/ir/peel.zx:254-265` 新增线性 `mut_bind_symbols` 扫，并在 `mutation/mut_project_target.zx:57-128`（每次 `hoistable_cow.zx:294` 遇 `Kind.MutProject` 触发）重复实现 `scanTopMutBinds` + 全表 `0..kinds.length` `Kind.Scope` 扫（L102 未用 `decodeOptional` 过滤 `none_id` 哨兵，L124 再做一次 `LookupBinding` 全扫）。
    - **6 个文件紧贴 `360L` 上限**：`analysis/ir/peel.zx`（`357L`）、`hoistable_cow_rhs.zx`（`355L`）、`exclusive_mut_birth_step.zx`（`351L`）、`exclusive_mut_param.zx`（`350L`）、`hoistable_cow.zx`（`349L`）、`hoistable_cow_call.zx`（`344L`）。
    - **`entry/inlined.zx` 耦合与 `thin_wrapper` 放开风险**：`inlined.zx:186-210` 将 `loop_leaf_ok` 绑死在 `wide && scan.has_switch`（漏掉非宽/无 `match` 的小标量循环叶子），而 `thin_wrapper`（`<= 24` 表达式）对任意被调方跳过 `has_call_alloc`，需紧盯 `plan-714` 的 `smoke_stage1` 体积、`emit` 与 `RSS`。
    - **多遍 `kinds.includes` 扫描**：`function_init.zx:45-58` 与 `entry_init.zx:24-31` 对 `kinds` 独立扫最多 3 遍，并将 `include_mut_env` 扩至所有含局部 `MutRef`/`MutWrite`+`Index` 的纯函数。

## 2. 后续执行与验收提示（供活跃会话参考）

1. **完成 `plan-714` 隔离测速后重点盯紧 `smoke_stage1.py`**：重点观察 `bin`（`thin_wrapper` 内联）、`emit`（`mut_project_target.zx` 与 `local_mut_index` 扩展）与 `max_rss` 是否相对 `15w_norm_low` 保持稳态；若出现爬坡或体积暴涨，立即收窄 `thin_wrapper` 或把 `mut_project_target.zx` 并入 `ir_lookup.zx`。
2. **收口 `plan-714` 后安排吸收 `DX-122`**：先补齐 `ir_lookup.zx` 的 `mut_bind` 支持并替换 `mut_project_target.zx` 重复扫描，顺手拆分已到 `350–357L` 的 6 个大文件，再继续后续热点优化；空闲时可清理 `packages/test/.zig-cache`（已涨至 `26G`）。
