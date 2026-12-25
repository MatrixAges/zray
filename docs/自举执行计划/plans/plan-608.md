# Plan 608 (`RSS-1c` + `RSS-1d` + `RSS-1e`)：削平 `05c` 倍增页池、`06b` 零拷贝包封与一次性前端页池回收

- **目标**：在 `HEAD = a708e77ca`（`w607-stage3`，3× 空载 `smoke_stage1.py` `10.51s / 326 MB`）基础上继续消除 `05c` `std.heap.ArenaAllocator` 倍增与原子 RMW、`06b` `slab_arena` `53 MB` 二次深拷贝及 `03f` 一次性前端通用堆扣留空壳页；本阶段先行锁定 **`RSS-1d` 完成** 与 `03f` / `05c3` / `06b` 大幅降峰且 **`avg wall <= 10.51s`（零降速硬红线）、`avg max_rss <= 315 MB`**（余下 `03e` `306 MB` 瞬态峰值、`05c3` `278 -> <= 245 MB` 与四分区 `06c` `360 MB` 峰值拆分至 Plan 609 推进）。
- **前置边界**：仅优化内存/性能路径，零功能删减，严禁触发 `MAX_SINGLE > +50` 或四类越界新增，三阶段 `stage2 == stage3` 逐字节一致。

## Pass 1 并发执行轨道（严格互斥 `--owns`）

- [x] **Track A (`w608-A-uniqueness-rss1c`)**：将 `uniqueness` worker 及 `driver`/`bodies`/`visits` 工作与回合暂存池从倍增 `std.heap.ArenaAllocator` 切换至单线程无锁 `zx.Arena`（含移除未用 `Round.arena`），保持单函数与回合有界回卷上限
    - `--owns`: `packages/genz/src/zx/uniqueness/root.zig,packages/genz/src/zx/uniqueness/program/driver.zig,packages/genz/src/zx/uniqueness/program/bodies.zig,packages/genz/src/zx/uniqueness/program/visits.zig`
- [x] **Track B (`w608-B-zero-copy-pack-rss1d`)**：`backends/zig/{cache.zig,modules.zig}` 为 `Cache` 增加 `adopted_arenas` 并直接接管 `pack_sources` 批次输出 `zx.Arena`（跳过 `allocSlab` + `@memcpy` 二次拷贝），同步将 `RenderWorker` `scratch` 调至 `1 MiB`
    - `--owns`: `packages/compiler/src/backends/zig/cache.zig,packages/compiler/src/backends/zig/modules.zig`
- [x] **Track C (`w608-C-oneshot-page-floor-rss1e`)**：`Resident.initOneShot` 将前端长寿元表/索引/发射池迁入页池分配并在 `releaseOneShotFrontend`（`03f`）整池 `munmap` 退回内核；`parse_cache.zig` 与 `module_result.zig` 停用 `smp_allocator` 锁死小页
    - `--owns`: `packages/compiler/build/resident/state.zig,packages/compiler/build/resident/files.zig,packages/compiler/build/resident/modules.zig,packages/compiler/build/shared_generation.zig,packages/compiler/src/zx/modules/parse_cache.zig,packages/compiler/src/zx/frontend/module_result.zig`

## Pass 2 并发执行轨道（严格互斥 `--owns`）

- [x] **Track P2-A (`w608-p2A-xml-scratch`)**：拆分 `parseBorrowedIndexedXmlWithScratch`，将 `.rx` 解析瞬态 XML AST 暂存移出长寿 `one_shot_frontend` 页池并按文件回卷至 `64 KiB`，消除 `01_inputs_done` `+100 MB` 误留
    - `--owns`: `packages/compiler/src/zx/frontend/format_xml.zig,packages/compiler/src/zx/frontend.zig,packages/compiler/src/rx/root.zig,packages/compiler/build/resident/modules.zig`
- [x] **Track P2-B (`w608-p2B-03e-window-arenas`)**：将 `ahead.zig` 与 `ParseCache.SyntaxChunk.arena` 切至单线程无锁 `zx.Arena`，并将 `preview.zx` 并发窗口乘子调整为 `workers * 4` 压低 `03e`
    - `--owns`: `packages/compiler/src/rx/analysis/project/mixed/ahead.zig,packages/compiler/src/rx/analysis/project/mixed/schedule/preview.zx,packages/compiler/src/zx/modules/parse_cache.zig`
- [x] **Track P2-C (`w608-p2C-memo-arena-and-emit-speed`)**：将 `uniqueness.Memo.arena` 切至无锁 `zx.Arena` 并回收 `RenderWorker` `2 MiB` 保留上限抹平 `+35ms` 尾差
    - `--owns`: `packages/genz/src/zx/uniqueness/memo.zig,packages/genz/src/zx/uniqueness/program/driver.zig,packages/genz/src/zx/uniqueness/basis.zig,packages/genz/src/zx/uniqueness/memo/table.zig,packages/compiler/src/backends/zig/modules.zig`

## Pass 3 并发执行轨道（严格互斥 `--owns`）

- [x] **Track P3-A (`w608-p3A-zx-arena-page-align`)**：修正 `packages/core/src/memory/arena.zig` 在 `page_allocator` 下的 16 KiB 页对齐与 256 KiB 步长封顶（非 `page_allocator` 分支行为不变），消除跨页碎片浪费与多余 `mmap`
    - `--owns`: `packages/core/src/memory/arena.zig`
- [x] **Track P3-B (`w608-p3B-restore-window8-and-driver-arena`)**：将 `preview.zx` 恢复为 `workers * 8` 消除 `03e` 耗时回退，并将 `uniqueness` `round_memory` 及 `analyzeWithConcurrency`/`driver.execute` 临时池切至无锁 `zx.Arena`
    - `--owns`: `packages/compiler/src/rx/analysis/project/mixed/schedule/preview.zx,packages/genz/src/zx/uniqueness/root.zig,packages/genz/src/zx/uniqueness/program/driver.zig`

## Pass 4 并发执行轨道（严格互斥 `--owns`）

- [x] **Track P4-A (`w608-p4A-arena-reset-and-step`)**：取消 `zx.Arena` `page_backed` 256 KiB 步长上限（保留 16 KiB 页对齐与最小页块），升级 `reset(limit)` 保留最大合预算单块并释出其余块，消除 `page reclaims` 暴涨
    - `--owns`: `packages/core/src/memory/arena.zig`
- [x] **Track P4-B (`w608-p4B-prepare-retain-trim`)**：清理 `uniqueness/function/prepare/retain.zx` 中零消费者的死数组拷贝（`nodes.finish`/`nodes.region` 与 `regions.*`）以空切片替代，削减 `worker.lasting` `05c` 驻留峰值
    - `--owns`: `packages/genz/src/analysis/uniqueness/function/prepare/retain.zx`
- [x] **Track P4-C (`w608-p4C-oneshot-borrow-plan`)**：一次性构建（`!keeps_memo`）开启 `Memo.borrow_planned` 使 `loaded.planned` 借用长期存活的 `ctx.allocator`，跳过 `6,181` 条 `Function.Plan` 在 `loaded.arena` 中的双份深拷贝，直接削低 `05c3` 峰值
    - `--owns`: `packages/genz/src/zx/uniqueness/memo.zig,packages/genz/src/zx/uniqueness/program/visits.zig,packages/compiler/src/backends/zig/library.zig`
- [x] **Track P4-D (`w608-p4D-03e-transient-trim`)**：回收 `parse_cache.worker_scratches`、调低 `full_chunk_limit=4` 并独立切分生成器分块，及时重置 `ahead` 工作暂存池并将 `preview.zx` 并发窗口调整为 `workers * 6`，压低 `03e` 瞬态高峰
    - `--owns`: `packages/compiler/src/zx/modules/parse_cache.zig,packages/compiler/src/rx/analysis/project/mixed/ahead.zig,packages/compiler/src/rx/analysis/project/mixed/schedule/preview.zx`

## Pass 5 并发执行轨道（严格互斥 `--owns`）

- [x] **Track P5-A (`w608-p5A-revert-p4d-thrash`)**：恢复 `preview.zx` 为 `workers * 8`、恢复 `full_chunk_limit = 12` 及热页池保留边界（取消 `worker_scratches`/`zx_scratches`/`check_scratches` 全归零与 `length < 4` 清窗口，保留生成器分块隔离及 `state.scratch` 回收），消除 `+42K page reclaims` 与 `+139ms infer` 抖动
    - `--owns`: `packages/compiler/src/zx/modules/parse_cache.zig,packages/compiler/src/rx/analysis/project/mixed/ahead.zig,packages/compiler/src/rx/analysis/project/mixed/schedule/preview.zx`
- [x] **Track P5-B (`w608-p5B-rx-type-suffix`)**：使 `rx` 模块编译期间扩展 `type_storage` 走瞬态 `scope.allocator()`，在 `module_compile.zig` 结束后仅抽提极小 `type_suffix` 传入 `SourceLink.Input`，消除每个并发 `.rx` 模块在 `ahead.arenas` 滞留 `2–4 MB` 整表副本导致的 `03e` `300 MB` 高峰
    - `--owns`: `packages/compiler/src/rx/analysis/flow_compile.zig,packages/compiler/src/rx/analysis/module_compile.zig,packages/compiler/src/rx/analysis/project/mixed.zig`
- [x] **Track P5-C (`w608-p5C-arena-shrink-in-place`)**：在 `zx.Arena.reset(limit)` 中优先尝试通过 `child.rawResize` 原地缩容超大页块保留热前缀页（并将 `limit == 0` 收口到 `rewind` 保持单文件净增 `<= +45`），减少释放重缺页开销
    - `--owns`: `packages/core/src/memory/arena.zig`
- [x] **Pass 5b 链接收敛修复**：在 `module_compile.zig` 与 `mixed.zig` 补充 `Body.base_types`、`count == 0` 切片偏移防护，并在 `!retain_metadata && !checks_internal_ir` 时统一置空 `nominal_types` 与构造 `type_suffix`（`0` 新增类型用空 `.{}`），修复 `materialize.rx` 链接报错；`w608-stage1` 实测 `10.38s` 平均墙钟（优于 `10.51s` 基线）、`306–315 MB` 峰值（`03f=125MB`、`05c3=278MB`、`06b=254MB`）

## 主控串行验收清单

- [x] `audit_wave.py --base HEAD --wave-gate --check-serve` 返回 `AUDIT=PASS`（`MAX_SINGLE <= +50`、零新增越界、零未引用导出）
- [x] 三阶段自编译 `w608-stage1`、`w608-stage2`、`w608-stage3`（`ReleaseSmall -Dgenerated-partitions=4`）全绿且 `w608-stage2 == w608-stage3` 逐字节一致（`3fb4d32ffcb178281d468bb8f57d07d36338873b6a5c27599d4115b844b5e5f8`、`17,482,480 B`）
- [x] 3× 严格空闲 `smoke_stage1.py` + `ZXC_PROFILE=1` 实测达标：`wall=10.47s / 10.52s / 10.49s`（avg `10.49s <= 10.51s`）、`max_rss=311 / 307 / 313 MB`（avg `310 MB <= 315 MB`，直跑 `10.38s / 307 MB`，`03f=125MB`、`05c3=279MB`、`06b=255MB`）、`ast_check=PASS`
- [x] `compiler Debug -p0/-p4`、`cli ReleaseSafe test`、`pkgs ReleaseSafe` 与 `packages/test` 全部 15 个目标（含 `test-arena`、`test-rt-debug`，`ReleaseSmall -p4 -j4`）全绿
- [x] `.cleanup-keep` 晋升、`clean_build_artifacts.py --apply`、文档同步更新与全量提交推送完成
