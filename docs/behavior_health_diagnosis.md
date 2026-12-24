# 行为健康诊断

- **最新更新时间**：`2026-12-23 23:05`
- **当前状态**：**健康（无跑偏/卡死/撞车；检出 `DX-43` 基数排序/`push`/映射热路径及基准归属错配，与 `smoke_stage1` 峰值 RSS 连续上涨预警）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 近两小时执行复核（21:05–23:05）

- **阶段推进正常**：`21:59` 已提交 `337961d07`（完成并勾选 `[x] AR-16`，落地 `FactIndex` 符号索引、`witness*.zx` 零搜索回放校验器、`ZXC_BACKEND_DIFF=1` 与取消单文件 `.zig` 50 行上限，诚实保留 `[ ] BT-12`）；`22:13` 启动 `plan-597`（`BT-16`），已于 `23:03` 在 `BT-16` 基准未过线后正常切回 `plan mode` 直读 Blood 标准库源码定位根因。
- **前期提醒闭环情况**：`DX-42` 已并入 `docs/todos_self_hosted.md`（尚未实施，`SKILL.md:413` 仍仅一行简述）；`604dd9bc`、`fabf060a` 及本轮 3 个子代理（`fee66be6`/`ac1509b2`/`8d092003`）均已及时清理，50 个子会话全部处于空闲；无 worktree、无残留 `--serve`/孤儿 `zig` 进程；本周期无新增用户指令。
- **`smoke_stage1` 趋势预警**：峰值 RSS 已由 `406–408MB` → `439–460MB` → **`518–529MB`（累计 `+28–30%`，单次净增 `+69–79MB` / `+16%`）**，耗时 `11.35–11.50s`（距 `12.0s` 硬门限仅余 **`0.50–0.65s`**），体积 `14.81MB`。需在后续波次关注 `bounds/` 内存驻留与冷耗时余量。

## 2. 本周期 `(g)` 深挖结论（已安全合入 `docs/todos_self_hosted.md` 为 `[ ] DX-43`）

活跃会话正在 `plan mode` 诊断 `BT-16` 性能差距，以下源码级实证可直接复用：

1. **`mem_runtime` 基数排序（`vec_sort_u64` `1.758ms` vs Blood `0.575ms` = `3.06x`）**：
    - `packages/genz/src/analysis/mem_runtime/scatter_small.zx:186` 与 `american_flag_scatter.zx:296` 显式设置了 `no_inline: true`，且 `scatter_small.zx:35,89-99` 在栈上分配 `tmp: [4096]T`（`u64` 占 `32 KiB`）并整体 `@memcpy` 回写，叠加运行时 `shift` 变量与每层 `[256]usize` `@memset`；
    - `.sort()` 输出 `if (cap != 0) operand_29 else ...`（`vec_sort_u64.zig:1908-1985`），使 `bounds/` 丢失 `len == 4096` 并在校验循环残留 3 处 `IndexOutOfBounds` 分支；
    - 新增 11 个 `.zx` 文件使 `mem_runtime/` 达 7,032L（手拼 AST 过于冗长，需抽短 builder）。
2. **`collections/append` 单元素 `push`（`bytes_push` `1.262ms` vs `0.860ms` = `1.47x`）**：
    - `packages/genz/src/analysis/collections/append/count.zx:24-25` 在每次单字节 `push` 迭代内发射 `try std.math.add(usize, len, 1)`，叠加 `reserveExclusive` 返回 3-word 结构体（`bytes_push.zig:1841-1849`）；应在 `len < cap` 热路径跳过溢出检查并直写，仅冷扩容路径检查。
3. **`map_runtime` 热路径与 `BT-16` 跨组基准绑定错配**：
    - `map_u64_lookup.zig:236-252` `findBucket` 仍为单字节线性探测（未做 16B SIMD `ctrl` 组匹配）；`map_insert_u64.zig:455-457` 每次插入均执行 `while ((new_len * 4) > (bcount * 3))` 重算；
    - `skills/blood-as-teacher/scripts/run_bench.py:175-190` 与 `run_subsystems.py:64-68` 把属于 `BT-17`（Drop/Scratch 回收：`map_insert_u64` RSS `546x`、`nested_map_vec_mut` RSS `106x`、`str_push` RSS `19x`）与 `BT-25`（`brc_10m_1t` `8.42x`）的基准混绑进了 `BT-16 --assert-target`。建议后续拆清 `BT-16`/`BT-17`/`BT-25` 各自独立过线基准，不要在 `BT-16` 内死磕跨组项（`zoekt_query` 已全面胜出：`4.28us` vs `9.05us`）。

## 3. 轻量提醒

1. 请维持 `smoke_stage1.py` `1200MB / 12.0s` 红线不动，并结合 `DX-43` 完成本轮 `BT-16` 最小正交改进后及时收口里程碑。
2. `DX-42`（`SKILL.md` 补全 `FixedArray<Struct, N>` 栈原地写示例与 `bounds/` 去重）仍待合适波次顺手收口。
