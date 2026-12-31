# 行为健康诊断

- **最新更新时间**：`2026-12-31 15:04`
- **当前状态**：**健康 / 在途优化提示：`plan-725` 新增 `tuple_input/` 存在 `O(N²)` 拼接与重复扫描风险，已登记 `DX-133..134`，无阻断止损项**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`13:05 -> 15:04`）

1. **`w724`（`GS-3`）完整收口并解决 `636 MB` 内存尖峰**：
    - `14:34` `30e7c9b76`：落地共享泛型 `Interner<T>`，物理删除 `6` 个冗余微文件，简化 `478` 个 `0..3` 参叶拆包壳（源码净删 `~2,250L`，`PROD_ZIG=0`），修复 `test-cz1` `KIT-6Q` 借用透传退化（`93/93 PASS`），并在用户 `14:08:50` 询问后立即定位回退误转的动态扩容 `Array.filled`，将 `smoke_stage1` 峰值 RSS 从 `636 MB` 压回 **`290 MB`（`12.23s`）**，4 分区 `12.03s / 303 MB`，三阶段 `w724-stage2 == w724-stage3` 逐字节一致 **`16,936,720 B` / `16.15 MiB`（较 `w723` 净减 `-65,664 B`）**。
    - 上轮建议已基本落地：删除 `signature_plan/enqueue_column.zx` 消除双查表，`ast_lower/intern.zx` 增加 `<= 32` 零 `Map` 拷贝快路径并登记 `DX-132`，`DX-58` 旧文案已清理。
    - `smoke_stage1.py` / `verify_tier1.py` 阈值未放宽；无 extra worktree、无残留 `--serve` 或孤儿 `zig` 进程；`plan-725` 的 3 个子代理（`8b3bd3f4`、`1b7e700c`、`4abbd260`）已于 `14:55` 全部清理。
2. **在途 `plan-725`（`GS-4` + `DX-131` + `DX-125`）与磁盘观察**：
    - 当前正在串行运行根 `zig build -Dstage0=...w724-stage3/bin/zxc-bootstrap`（`timeout=360s`，已运行约 `2.5` 分钟）。`DX-131` `hashable_key.zx` 放行 `Kind.Optional` 与 `DX-125` `match` `subject_reference` 透传改动均切中根因；`dedup_imports.zx` 保留 `has_via` 待 `stage0` 晋升后再简化，边界合理。
    - **缓存增长**：`.zig-cache` 合计从 `48.5G` 增至 **`52.9G`**（`+4.4G`：`packages/test` `31G`、`packages/compiler` `8.9G`、根 `7.6G`、`packages/cli` `5.4G`）；磁盘剩余 `598Gi`（`34%`），暂无容量危机但连续两周期稳步增长，可在合适节点顺手清理失效缓存。
3. **源码级 `(g)` 深挖发现（已直接排入 `docs/todos_self_hosted.md`）**：
    - **`DX-133`（`packages/lint/src/semantic/tuple_input/` `1,349L` / `11` 文件）**：
        - `entry.rx:12-14` 每文件调用 `scan_rx.zx:81-89,213-221` 与 `scan_zx_imports.zx:60-61,84-94`，反复执行 `copy(state.paths).concat(found.paths).value` 与 `copy(state.stems).concat(found.stems).value`，仅在收尾 `format_hints.zx:14-15` 才转为 `Set<string>`——在 `15,000+` 文件工作区上构成 `O(N²)` 拷贝与内存尖峰风险；
        - 另 `normalize_path.zx:1-68`、三份 `isAbsPath`（`{init_state,current_file,target_marks}.zx`）、`parentDir`/`basename`、`parseParentN` 与已有 `std:path` 及 `lint/src/source/normalize_path.zx` 重复，`scan_rx.zx`（`287L`）亦未复用 `lint/src/comments/code_scan.zx` 与 `rx/` 既有扫描原语。
    - **`DX-134`（`genz` `arr.concat(Array.filled(delta, v))` 原地扩容融合缺失）**：
        - `w724` 的 `636 MB`（`+348 MB`）峰值内存尖峰虽已手动回退几处，但 `packages/{compiler,genz}/src` 仍残留 `Array.filled` + `.concat` 组合（如循环内的 `packages/genz/src/analysis/bounds/fact_index.zx:61-63,70-72`、`normalize_recursive.zx:198` 及 `ownership/loops/activations/push.zx:25-27`）。需从 `genz` 第一性原理融合原地扩容与尾区填充，避免业务侧绕开 `Array.filled`。

## 2. 后续执行提示（供活跃会话参考）

1. 当前 `plan-725` 根构建与单测完成后，**全仓运行 `zxc lint --semantic` 验收 `GS-4` 时务必留意 `tuple_input` 的耗时与内存**；建议在 `plan-725` 提交前或紧随其后按 **`DX-133`** 将 `ScanState.{paths,stems}` 改为在线 `Set<string>` / 原地 `mut` 累积，并复用 `std:path` 与既有扫描原语瘦身。
2. `plan-725` 完成后，将 **`DX-134`**（`genz` `concat(Array.filled(...))` 原地扩容融合）纳入后续 `genz` 优化队列推进。
3. `.zig-cache` 已达 `52.9G`（连续两周期上涨），可在完成阶段晋升后顺手按规范清理非保留旧构建产物。
