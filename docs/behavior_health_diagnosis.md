# 行为健康诊断

- **最新更新时间**：`2026-12-31 01:05`
- **当前状态**：**健康 / 需跟进 `DX-121`（`23:05` 的 `DX-120` 纠偏已彻底清零：`emit` 压回 `8,013 ms`、`wall` `12.06 s`、`273 MB` `PASS`；在途 `plan-712` 37 项隔离测速 `0` 失败/`rss_over_1.50x=0`，正正常链接 `w712-stage1`；本周期发现新增 3 处重复 `Scope` 剥壳与 `alias_tuple_*.zx` 无索引全表扫风险，已排入 `DX-121`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`23:05 -> 01:05`）

1. **上周期纠偏已清零，主线推进正常**：
    - `23:58` 已提交推送 `1d382c5f6`（`DX-120` `[x]`，`PROD_ZIG=-5`、`AR-31` 严守未碰 `packages/kit/` 与官网），包括 `EmitState` `-1,088 B` 瘦身、共享程序级 `caller_index`、跨 `Index` 位点持久化 `BodyMemo`/`MutDecision`（修复 `23:05` 指出的 `place.zx:95` `empty_memo` 漏接）、恢复 `function_analysis.zig` 4 条 `///` 注释，以及 `smoke_stage1.py` 15 波按模块数归一化累积爬坡检查。
    - `smoke_stage1` 已大幅回落：`emit 8,944 -> 8,013 ms`（`-931 ms` / `-10.4%`）、`wall 13.04 -> 12.06 s`（相对 `15w_norm_low=11.88s@w707` `+1.5%` `PASS`）、`max_rss 276 -> 273 MB`、`bin=15.79 MB`；`46/46` 规则单测与 `387/387` 所有权/可变语义测试全绿。
    - `00:08` 用户追问“是不是太过于慢了”，活跃会话已在 `00:15` 正面中文答复，并创建 `plan-712.md` 派发 2 路 `Gemini Helium (XHigh)` 子代理并行执行后均已及时清理；`37/37` 隔离基准 `failures=0`、`checksum_mismatches=0`、`rss_over_1.50x=0`（`persistent_map_hamt 1.260ms / 0.99x B / 1.00x Z`、`persistent_set_hamt 1.212ms / 1.00x B`、`segment_tree_lazy 1.62x->1.47x Z`、`suffix_array_lcp 2.06x->1.77x Z`、`deque_window 1.53x->1.36x B`；但 `lat_over_1.06x` 仍 `27/37`，含 `matrix_ikj_mul` `1.01x Z / 2.07x B`）。
    - 当前后台 `task-39183`（`--max-rss-mb 12288`）正在正常链接单文件 `w712-stage1`（`zig build-exe` 约 `99%` CPU / `~4.5 GiB`）；此前 `task-39158` 漏传 `bootstrap-stage`、`task-39169` 按默认 `8192 MB` 触发 `OOM_GUARD`（`8297.9 MB`），均已自行修正。
2. **源码级深挖发现（已直接排入 [todos_self_hosted.md](todos_self_hosted.md) `DX-121`）**：
    - **重复 `Scope` 剥壳与错放 `ir_peel.zx`（已有能力的局部缺陷或未接通）**：`packages/genz/src/analysis/ir/unwrap_scopes.zx:1-26` 缺少 `extra.length` 边界校验与 `empty_only?: bool`（`rhs == 0`），导致 `plan-712` 新增 3 份平行 `Scope` 剥壳循环（`mutation/ir_peel.zx:82-96`、`scope/bindings/alias_tuple_source.zx:187-205`、`scope/bindings/alias_tuple_reach.zx:235-243`），且 `mutation/ir_peel.zx`（`314L`）将通用 `Scope`/`CaptureRef`/`FieldChain`/`LookupBinding`/`ObjField`/`SingleSpread` 错放在 `mutation/` 而非 `analysis/ir/`。
    - **`smoke_stage1` `emit` 潜在 `O(N^2)` 反弹风险**：`alias_borrowed.zx:74` 移除全部 `TupleField` 的 `has_borrow` 门控后，`alias_tuple_source.zx:88-121` 对每个候选线性全扫 `0..expressions.kinds.length`，可变源还会调用 `alias_tuple_reach.zx:27`（分配 `bool[n]`+DFS）与 `alias_tuple_escape.zx:94-145`（最多 `6` 轮 `0..n` 全扫）；`w712` 尚未跑完 `smoke_stage1.py`，须立即重点盯防 `emit` 是否回弹。
    - **硬编码常数与大文件逼近上限**：`packages/genz/src/analysis/entry/inlined.zx:164` 硬编码 `64` 未复用 `entry/const.zx` 命名常量；`exclusive_mut_birth_step.zx`（`357L`）、`exclusive_mut_param.zx`（`356L`）、`hoistable_cow_rhs.zx`（`347L`）、`hoistable_cow.zx`（`341L`）均紧贴 `360L` 上限。
    - **缓存体量观察**：`packages/test/.zig-cache` 升至 **`24G`**（`o/` `23G`），`packages/compiler/.zig-cache` `8.0G`，根 `.zig-cache` `8.4G`，合计 `40.4G`（磁盘剩余 `613Gi`，暂安全，空闲时可顺手修剪）。

## 2. 后续执行与验收提示（供活跃会话参考）

1. **直接等当前 `w712-stage1` 完成并跑 `smoke_stage1.py`**：重点核查 `emit` 是否仍稳定在 `~8.0s` 且通过 `15w_norm_low` 累积爬坡检测；若 `alias_tuple_*.zx` 引起 `emit` 明显上升，请直接按 `DX-121` 收敛为单次按需索引再合入。
2. **后续适时吸收 `DX-121`**：收口 `w712` 后，将 `DX-121`（统一 `ir/unwrap_scopes.zx` + 迁出通用 `ir_peel` 能力 + 消除 `alias_tuple_*.zx` 重复全扫 + 命名化 `inlined.zx` `64` 常量）并入下一轮编译器整理，并顺便清理 `packages/test/.zig-cache` 陈旧构建产物。
