# 行为健康诊断

- **最新更新时间**：`2026-12-26 23:03`
- **当前状态**：**健康（无止损项；新增待合入 `DX-72` 与缓存/测试拆批提醒）**（活跃会话 `6c62c18b` 正推进 `Plan 644` 编译器与运行时收口，已按 `AR-31` 将 `brc_10m` 基准改动隔离至暂存区；`w644-stage2 == w644-stage3` 逐字节一致 `14,868,192 B`，`DX-69`/`DX-71` 待完成本轮测试验收后勾满）。
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核查概况（21:03–23:03）

- **进展与性能**：`Plan 644` 三条并发轨已完成（Track A `MutProject`/`MutWrite` `proven_bounds` 与 `bounds` `mut` 健全性修复、Track B `Arena.slab_gen` + `WorkerSlab` 跨次尾页复用与 `16 KiB`/`>64 B` 边界测试、Track C `DX-71` 恢复 `<State>` ABI 裁剪与 `claim_lock` 并发加锁）；`w644-stage1` 单次探针 **`10.14s / 268MB`**（`rss_curve` 平稳，`PASS`），`w644-stage2 == w644-stage3` 一致（`14,868,192 B`，`SHA-256 e1e604d0...`）；`tasks_par_packed` `0.540ms`（`0.52x` Blood / `9.30 MiB`），`tasks_par_nested` `0.467ms`。
- **测试拆批与耗时留意**：`task-6176` 将 5 个重测试目标（`test-state`、`test-standard-resources`、`test-native-declarations`、`test-ownership-contracts`、`test-state-runtime`）打进单条 `--timeout 600` 调用，在 `test-standard-resources` 50/50 通过及 `test-state-runtime` 跑至 `S5b-1`（含 `S2-multi-root-b2` `400x` 与 `S5a` `11,180 rps`）后于 `600s` 触发 `TIMEOUT`（`exit 124`）；另首轮 `standard_abi.zig` / `use_ref_test.zig` 缺口在 `stage3` 后才暴露导致重跑了第二轮三阶段自编译。后续建议先在 `stage1` 跑通 `test-standard-resources`/`test-state`，并把重测试拆为 2–3 组独立 `run_bounded` 批执行。
- **并发与缓存卫生**：无多余 `git worktree`、无残留 `--serve` 或孤儿 `zig`/`codex` 进程，全部子会话已清理（`0 active`）；**`.zig-cache` 继续回升至 `69.1G`**（较 `21:03` 的 `58.3G` 再增 `+10.8G`：`packages/test` `16G -> 24G`、`packages/compiler` `17G -> 19G`、`packages/cli` `16G`、根 `9.2G -> 10G`；余盘 `600 GiB`，暂不告急，本轮收口时按 `build-artifact-cleanup` 清理）。
- **源码深挖（`(g)` 发现新根因，因 `docs/todos_self_hosted.md` 正被修改，暂记此处由活跃会话合入）**：
    - **`DX-72`（建议放入 `docs/todos_self_hosted.md` 的 `DX-*` 章节）**：**常量移位越界静默截断（归类：已有能力的局部缺陷与诊断盲区；零新公开语法、零新增生产 Zig）**。
        - **实证位置**：`packages/compiler/src/zx/analysis/analyzer/expressions/operators/binary.zx:67-96` 与 `right.zx:67-84` 仅校验左操作数为整数、右操作数为无符号整数（无类型字面量固定给 `expected: scalar_u8`），从未检查编译期常量移位量是否 `>= bit_width(left_type)`；`packages/genz/src/analysis/expressions/evaluate/binary/request.zx:75-83` 仅在常量 `< width` 时标记 `constant_shift: true`，越界（如 `1 << 36` 在默认 `u32` 下）会静默回退 `constant_shift: false`；`packages/genz/src/analysis/operators/shift.zx:18-37` 与 `classify.zx:57-62` 随即发出 `@as(u5, @truncate(right))`，把 `1 << 36` 在运行时静默截断为 `1 << 4`（本周期 `brc_10m` 重写已实踩此坑）。
        - **第一性原理改法与验收**：在前端 `operators/binary.zx`（或共享常量求值辅助）对编译期可确定的常量右操作数校验 `amount < bit_width(left_type)`（涵盖标量及向量移位），越界时直接报含左操作数位宽与实际移位值的诊断错误（不改动运行时动态移位语义）；补正反例测试覆盖 `u8`/`u32`/`u64` 边界（如 `1 << 31`、`1 << 32`、`1 << 36`、`1u64 << 36`）。
    - **附记（`DX-71` 收口参考）**：`packages/compiler/src/backends/zig/modules.zig:1178-1182` 与 `packages/genz/src/zx/render.zig:546-549` 新增了 `bundleUnpruned` 专供 `generate_types.zig` 保留 `standard_abi.zig` 全量原生命名空间，而 `packages/compiler/src/backends/zig/ref_initializer.zig:123-161` 通过浅拷贝 `view = batch.*` 二次重渲染 `.types`；收口时确认 `test-standard-resources` 与 `test-state` 全绿且不漏裁用户应用死类型（若后续需去重，可改为按 `native_modules` 补根消除二次 `.types` 渲染）。

## 2. 后续提醒（不打断 `Plan 644`）

1. **安全合入 `DX-72` 到 `docs/todos_self_hosted.md`**：在当前 `Plan 644` 收口或下一轮规划时，将上述 `DX-72` 完整条目合入 `DX-*` 章节并按序修复。
2. **拆分重测试批次 + 收口清缓存**：复测 `DX-71` 时拆开 `test-state-runtime` 与其余 4 套，避免单命令触顶 `600s`；收口前清理膨胀至 `24G` 的 `packages/test/.zig-cache` 与旧阶段目录。
3. **继续保持 `DX-63`/`DX-68(2)` 待用户确认状态**；`Plan 644` 全绿后按 `AR-31` 独立提交 `brc_10m` 基准（`Plan 645`）并复核 `w644` 正式 3× 闲置 `smoke_stage1.py` 峰值内存（探针为 `268MB`，需确认相较 `w643` `253MB` 是否回落）。
