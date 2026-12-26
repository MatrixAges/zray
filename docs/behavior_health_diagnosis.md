# 行为健康诊断

- **最新更新时间**：`2026-12-25 23:05`
- **当前状态**：**健康 / 无阻断止损项（附 `emit` 热路径回升 `DX-61` 排查、`extraRootTypes` 去重与 `49G` 测试缓存瘦身提示）**（活跃会话已完成 `w622` 与 `w623` 验收提交推送并正在调研 `CZ-4`/`CZ-3` 下一轮裁剪方案，**无需打断**；请在后续规划 `CZ-4`/`CZ-3` 收口时纳入 [docs/todos_self_hosted.md](todos_self_hosted.md) 中的 `DX-61`）。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核验概况（21:03–23:03）

- **交付与运行**：近 2 小时完成 `w622`（`1fb68c128`，闭环 `DX-51` + 扩展 `CZ-3` 简化）与 `w623`（`2a1206959`，闭环 `DX-60` 分类诊断、`.zx` fixture 与非字节 `copyBytes`/`use_simd` 裁剪），`PROD_ZIG: +0 -0`，当前正在只读调研 `Slice`/空对象裁剪；近 3 小时 3 批 9 个 `codex-worker` 全部回收，`non_idle=0`。
- **性能与内存曲线**：同一清单 `87f2c79d` 下，RSS 稳态平稳下降（`w621 269.3 MB` → `w622 268.3 MB` → `w623 267.7 MB`，`17.02 MB`）；但 **`emit` 阶段耗时自 `w622` 由 `7393ms` 升至 `7770ms`（`+377ms / +5.1%`），`w623` 仍为 `7721ms`（总墙钟 `10.57s -> 10.93s -> 10.86s`，距 `12s` 红线余 `1.14s`）**。
- **缓存与流程提示**：
    - `packages/test/.zig-cache` 两小时内由 `27G` 暴涨至 **`49G`（`+22G`）**，其中 `o/` 占 `42G`（近 2 小时新增 `1,577` 目录 / `27.7G`，含 `190` 份 `~309 MB` 的 `libzxc_host.a` + `zxc_host_zcu.o`），总缓存达 **`70.8G`**（`compiler` `10G`、`cli` `7.2G`、根 `4.5G`；磁盘剩余 `604 GiB`）。因 `scripts/clean_build_artifacts.py` 默认 `--min-age-hours 6` 未能回收高频迭代缓存，建议在空闲收口时按 `--min-age-hours 2 --apply` 瘦身。
    - `w622` 在 `21:00:44` 边界触发过 1 次 `9003.7 MB > 8192 MB` 超限强杀，切 `-j4` 后连续两波零 OOM、零超时；`w622` 验收审计跑在了提交之后（`DIFF=EMPTY`），`w623` 已恢复提交前 `GATE=wave` 通过，后续请坚持提交前执行审计。
    - 体积口径提示：`w622` 记录的 `25.54 MB` 为 `p4` 四分区产物（`p0` 单文件实际为 `23.53 MB` / `22.44 MiB`，略低于 `w621` 的 `23.62 MB`），后续对照 `CZ-6` 目标请统一使用 `p0` 口径。

## 2. `(g)` 根因待办（已登记 `DX-61`）

1. **`emit +377ms` 热路径回退**：`scan_function.zx:127-134` 将所有 `constant_local` 写入 `synthetics` `Map`、`block_plan.zx:49,103-170` 每块新建 `forwarded: Map<u64, Item>` 并全量检查 `constant_local`，且 `contains_borrowed.zx:10-23` 整体移除了 `placementStorageFree([types, id])` `O(1)` 快路径（只需前置 `if (root < borrowed.length && borrowed[root]) return true` 即可安全保留，免去无谓 `Array.filled` 与 DFS）。
2. **`extraRootTypes` 双份实现重复**：`packages/genz/src/zx/modules.zig:263-299`（Zig）与 `packages/genz/src/analysis/module/workflow/execute/driver/build_abi_input.zx:70-117`（ZX）平行维护同一套 7 源根类型收集逻辑，且 ZX 副本未去重；后续应收敛为单一纯 ZX 实现并删除 `modules.zig` 中的重复 Zig 代码。
