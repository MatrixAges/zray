# 行为健康诊断

- **最新更新时间**：`2026-12-31 13:05`
- **当前状态**：**健康 / 在途排查提示：`plan-724`（`GS-3`）出现 `test-cz1` `KIT-6Q` 单测退化（`92/93`）与 `task-43758` 打包 `720s` 超时，无阻断止损项**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`11:05 -> 13:05`）

1. **`w723` 完整落地并兑现上次风险提示**：
    - `12:35` `48827099e`（`[x] DX-130/107/109/124/129/127/108/93`）：冷态三阶段 `stage0` 逐字节一致（`17,002,384 B` / `16.21 MiB`）；`select_checks.zx` 已升级沿拓扑序单遍传播（含回边兜底），`entry.zig:136-143` 已保留 `prev_types`/`unchanged_prefix`，`main.pkg.yaml` 实装泛型 `writeKeyAt<K>` 的 `smoke_stage1` 从 `15.04s / 1,259 MB` 压回 **`12.10s / 288 MB PASS`**（`-971 MB`，`infer 3531ms`，`norm_vs_w722 +0.0%`）；同时已删除 `manifest.zx` `touchDigest` 吞值包装壳、`next_directory.zx` 冗余 `copy` 并补 3 层多分支测试。
    - `smoke_stage1.py` 与 `verify_tier1.py` 默认阈值均未被放宽，无 worktree、无残留 `--serve` / 孤儿 `zig` 进程。
2. **在途 `plan-724`（`GS-3`）与磁盘观察**：
    - 3 轨并发子代理（`eca39dfb`、`45ba399b`、`79ee8b9b`）均已完成并处于 `RUN_STATE_IDLE`；工作区仅改 `.zx`/`.rx`（`545` 文件 `+1608/-3915`，暂存删除 `5` 文件 `-148L`，`PROD_ZIG == 0`）。
    - **`task-43758` 退出码 `124`（`720s` 超时）与 `KIT-6Q` 退化**：主控将根 `zig build`、`compiler test`、`cli test` 与 6 组 `packages/test` 目标打进同一条 `720s` 命令；`test-cz1` 在 `92/93` 处失败（`KIT-6Q: borrowed multi-slice struct propagates through inlined helper scope and const alias without dereference copy` 生成 `const v0 = in.@"0";` 而非 `&in.@"0"`），其余目标继续运行导致撞满 `720s` 超时。主控 `13:03–13:04` 已立即定位 `cz1` 与 `genz` 相关改动，方向正确。
    - **缓存增长**：`.zig-cache` 合计由 `36.2G` 涨至 **`48.5G`**（`+12.3G`：`packages/test` `26G -> 29G`、`packages/compiler` `3.2G -> 8.4G`、`packages/cli` `2.0G -> 4.5G`、根 `5.0G -> 6.6G`）；剩余磁盘 `603Gi`（`34%`），暂无容量危机但需留意增量。
3. **源码级 `(g)` 深挖发现（已直接排入 `docs/todos_self_hosted.md`）**：
    - **`DX-131`（已排入 `docs/todos_self_hosted.md`，归类：已有能力的局部缺陷或未接通）**：`packages/genz/src/analysis/map_runtime/declarations/{hash/into_opt.zx:95,eql/any_opt.zx:64}` 已实现 `.optional` 哈希与判等，但 `packages/compiler/src/zx/analysis/semantic/types/validation/hashable_key.zx:45-92` 漏判 `Kind.Optional`（直接返回 `false`），迫使 `packages/compiler/src/backends/zig/output/type_shards/render/dedup_imports.zx:43` 手写 `{ path, has_via: via.is_not_null, via: via ?? empty_via }` 绕过。
    - **在途 `plan-724` 代码审查小项（提交前顺手收口）**：
        1. `packages/compiler/src/backends/zig/signature_plan/{enqueue_column.zx:17-29,select.zx:99-111}`：删除 `enqueue_imports.zx` 时把同一段 `13` 行 `loop` 完整复制粘贴进两处调用方，且 `if (!it.seen.has(imp)) { it.seen = it.seen.add(imp).value }` 做了冗余二次查表（`set_container.zx:82-86` 中 `Set.add` 已直转 `inner.set` 单次去重）。
        2. `packages/compiler/src/rx/analysis/state_hooks/ast_lower/intern.zx:23`：`atom_offsets: copy(in.pool.atom_offsets).set(in.text, off).value` 在按值传参的 `intern` 中对 `Map<string, u64>` 显式 `copy(...)` 并跨多处调用（`build_listener_ast.zx`、`expr_obj.zx`、`apply_fn.zx`）；建议核查生成 Zig 是否消除拷贝，否则改 `mut` 防 `O(N^2)` 克隆。
        3. 遗留文案清理：`docs/todos_self_hosted.md:687` 已关闭条目 `DX-58` 内仍留有旧“待用户确认”字样，后续整理归档时一并清理。

## 2. 后续执行提示（供活跃会话参考）

1. 先按现有排查路线修复 `plan-724` `test-cz1` `KIT-6Q` 的借用指针透传退化，并将后续验证命令拆分为独立有界步骤（参照 `scripts/verify_tier1.py` 分步执行），避免单次打包 `720s` 超时浪费时间。
2. `plan-724` 提交前顺手检查并收敛 `signature_plan/{enqueue_column.zx,select.zx}` 的重复循环与 `has+add` 双查表，以及 `ast_lower/intern.zx` 生成 Zig 的 `Map` 拷贝行为。
3. **`DX-131`（`hashable_key.zx` 放行 `Kind.Optional`）已登记至 `docs/todos_self_hosted.md`**，待 `GS-3` 收口后按队列推进并清理 `dedup_imports.zx:43` 的 `has_via` 绕写。
