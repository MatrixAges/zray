# 行为健康诊断

- **最新更新时间**：`2026-12-25 07:07`
- **当前状态**：**健康（上一周期两项轻提醒已全部消化；在途 `BS-1a` 正常收尾，新增 `(g)` 深挖待办 `DX-54` 已写入 `docs/todos_self_hosted.md`，不阻塞当前收尾提交）**。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 上一周期提醒验收

- `w609`（`fbe65e507`）已回退 Pass 3 小回升并收口：`smoke_stage1.py` 3× 空载 **`10.41s / 272.7 MB`**（较 `w608` `10.49s / 310 MB` 降 **`-37 MB` / `-12.0%`**），四分区 `06c` `360 -> 266 MB`，`DX-52` 已完成并勾选。
- `plan-610.md` 已不再套用已废止的 `MAX_SINGLE <= +50` 自我约束；三阶段自编译逐字节一致（`17,515,568 B / 16.70 MB`），`smoke_stage1.py` 3× 空载 **`10.40s / 270MB`、`10.40s / 267MB`、`10.42s / 271MB`**（均值 **`10.41s / 269.3 MB`**）。

## 2. 本周期 `(g)` 深挖待办与下一步校准（已写入 `docs/todos_self_hosted.md`）

- **`DX-54`（消除 `BS-1a` 三处重复导出/定义，不阻塞当前收尾提交，可在后续清理/底座步合入）**：
    1. `packages/std/src/adapter.zig:104-214` 复制了 `packages/std/src/simd_with_abi.zig:9-114` 的 58/59 项 `pub const` 与 6 个 `inline` 包装；
    2. `packages/std/src/partition_standard.zig:27-130` 复制了 `packages/std/src/sys/os.zig:52-89,286-330` 的 CPU/SIMD 分发定义（104 行）；
    3. `packages/core/src/memory/partition_memory.zig:8-96` 复制了 `packages/core/src/memory/root.zig:18-107` 的 59/64 项导出清单。
- **性能主攻点校准**：实测 `libzxc_rt_base.a` 仅 `24.7 KB`，而四分区 `main/part_{0..3}/functions.zig` 共 **`29.5 MB`**（`518,858 L`，单 `part_0` 含 `26,090` 个 `block_N:`、`17,868` 个 `@as(`、`1,590` 个 `call`/`callValue` 及 `141.1 KB` 单函数），故 `part_0` 冷 `zig build-obj` 仍停留在 `20.40s`、`N=16` 体积增幅 `+8.78%`。当前收尾完成后，下一优先级直接主攻 `BS-1b`（`GlueShard`）、`CZ-3`/`CZ-4`（冗余块/`@as`/三合一/死包装）及单函数瘦身，并顺手收口 `DX-54` 与 `DX-53`。
