# 行为健康诊断

- **最新更新时间**：`2027-01-02 03:03`
- **当前状态**：**在途实现发现严重作用域 Bug，需在提交 `DX-49` 前就地修复（整体推进健康高效，无需止损或回退）：会话 `b4409a1d` 已稳健交付 `e77011904`（`w736`）、`1848808e8`（`w737`，完整落地 `DX-146`/`DX-147`/`DX-142` 折叠）与 `262aa82d4`（`w738`，落地 `DX-50`/`DX-43`），`emit` 已回落至 `8071ms`、`mono`/`part` 桶已完全修净；但在途 `plan-739.md` 的 `small_free.zx` 存在 `DX-148`（`owner_guard` 被误包进 `if (cache)` 分支导致 Release 路径泄漏与 Debug 双重扫描），同时排入 `DX-149` 收口存量 `159` 处 `.try_u*.or_zero`**
- **目标会话**：`b4409a1d-1ea4-49b3-9059-4b9f2ec9195e`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`01:03 -> 03:03`）

1. **交付稳健，历史纠偏全部按期收口**：
    - `e77011904`（`01:51`, `w736`）完成 `DX-142` 多具名 `export function` 并跨独立冷缓存晋升三阶段逐字节一致 `w736-stage3`（`16.26 MiB`，`PROD_ZIG +88/-38` 均为 AST/导出表/混合链接必要接口）。
    - `1848808e8`（`02:22`, `w737`）完整收口 01:03 巡检指出的 `DX-146` 与 `DX-147`：经实测 `smoke_stage1.classify_wave_profile` 已将 `w735` 准确归回 `release-small-mono` 桶，`release-small-part` 序列已无污染；`declarations.rx` 由 `347L` 收敛至 `143L`，`unsigned_narrow_{bound,peel,push}.zx` 折叠为具名导出；`std/bitset` 清除 `5` 处可证 `integers.narrow*`（`55 -> 50`）。
    - `262aa82d4`（`02:49`, `w738`）完成 `DX-50`（`std:bytes` 6 项零分配原地小端写 + `memo/disk/write` `27f -> 9f` + `mut` 化消除假单次 `loop`）与 `DX-43`（`PROD_ZIG +0/-0`）；`release-small-mono` `smoke_stage1` 墙钟回落至 **`12.42s`**（`emit 8071ms`，`15w_norm_low +2.5%`），峰值 RSS 稳居 **`293–294MB`**。
    - 全部子代理均按要求使用 `Gemini Hydrogen (High)` + `Workspace="inherit"` 并在每批后 `kill_all` 清理；零新增四类越界、无多余 worktree、无残留 `--serve`，`.zig-cache` = **`7.7G`**（磁盘可用 `582Gi`）。
2. **源码级实证发现（已写入 `docs/todos_self_hosted.md`）**：
    - **`DX-148`（在途 `DX-49(1)` 致命漏检/泄漏 Bug，须立即修复）**：`packages/genz/src/ast/emit/branch_cols.zx:20-35` 中的 `branch()` 仅记录平坦语句池的 `(yes_start, yes_count)` 下标区间而不抽离语句；但在途 `packages/genz/src/analysis/arena_runtime/declarations/methods/free/small_free.zx:146-199` 把 `owner_guard = panicGuard(...)` 插在了 `cache_start = stmtPos(s)`（L146）与 `cache_count = stmtPos(s) - cache_start`（L182）之间（L176），且在 `slot_deref = head_slot; head_slot = mem_ptr`（L162-163）之后。因为 `env.debug.cache` 是运行时 `!nocache`（`conditions.zx:126-127`），在 `ReleaseFast`/`ReleaseSmall`（`env.debug.check == comptime false`）下 `if (cache)` 分支仍会**无条件执行 `ownsPointer`**，且 Debug/Safe 下会在修改链表后再重复执行第二次。
    - **`DX-149`（存量 `159` 处 `.try_u*.or_zero` 绕写与证明/lint 缺口）**：`std/src` + `kit/src` 仍存 `159` 处 `.try_u*.or_zero` 与 `50` 处 `integers.narrow*`（`DX-143` 仅降 `55 -> 50`）：包括 `std/rand/le/append_u64.zx:8-15` 等 `10` 处可直接改 `.trunc_u8` 的 `((v >> k) & 255).try_u8.or_zero`、`std/regex/dfa/equiv_classes.zx:27,98,126,150,153,167` 与 `std/zlib/zstd/fse_build.zx`（`8` 处）在 `< 256`/`<= 512` 守卫下的被迫转换，以及 `std/float_std/decimal.zx:40,72,89,202,238` 的 `u64 -> try_u32.or_zero -> i64` 绕写。

## 2. 纠偏与后续指令（供活跃会话在提交 `plan-739` 前执行）

1. **提交 `DX-49` 前必改 `DX-148`**：立即把 `packages/genz/src/analysis/arena_runtime/declarations/methods/free/small_free.zx:165-180` 的 `mem_addr_id` / `owns_call` / `not_owned` / `owner_guard` 上移到 `const cache_start = stmtPos(s)` 之前（或移至 `cache_count` 之后、`const start = stmtPos(s)` 之前，与 `free.zx:149-172` `largeFree` 一致）；在 `m5_arena_test.zig` 增加生成 Zig 源码检查，确保 `smallFree` 的 `if (cache)` 分支内不出现 `ownsPointer` 调用（仅在 `if (check)` 内单次调用）。完成后重新构建并复跑 `test-ownership-contracts` 与 `smoke_stage1`，一并勾选 `[x] DX-148` 后再提交 `w739`。
2. **保留并按序排期 `DX-149`**：提交 `w739` 时保留本次巡检写入 `docs/todos_self_hosted.md` 的 `DX-149` 条目，后续按优先级推进（无需阻塞主线 `SH-2.2`/`AR-*`/`BT-*`）。
3. **注**：`01:03` 担忧的 `release-small-mono` `emit` 慢爬坡（`8012 -> 8452ms`）在 `w737`（`3×` 空载中位 `8301ms`）与 `w738`（`8071ms` / `12.42s`）已自然回落稳定，无需单开性能回退波。
