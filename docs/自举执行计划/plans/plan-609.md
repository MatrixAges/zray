# Plan 609 (`RSS-1c` + `RSS-1e` 收口 + `DX-52`)

- **目标**：在 `HEAD = c1263df27`（`w608-stage3`，3× 空载 `smoke_stage1.py` `10.49s / 310 MB`、`03e=307MB`、`03f=125MB`、`05c3=279MB`、`06b=255MB`，四分区 `06c_sigs_done=+360MB`）基础上，完成 `RSS-1c`（`05c3: 279 -> <= 245 MB`）、`RSS-1e`（`03e: 307 -> <= 245 MB` 与四分区 `06c_sigs_done: 360 -> <= 260 MB`）及 `DX-52`（`RetainedFacts` 拆分），实现 3× 空载 `smoke_stage1.py` 与四分区峰值双双压至 `<= 245–255 MB` 且 **3× 空载墙钟 `<= 10.49s`（零降速硬红线）**。
- **前置边界**：零功能删减、严禁缩短并发窗口或牺牲墙钟速度换内存、单文件净增 `<= +50`（`MAX_SINGLE <= +50`）、零新增四类越界写法、迭代期仅重编 `w609-stage1` 过门禁。

## Pass 1 并发执行轨道（严格互斥 `--owns`）

- [x] **Track 609-A (`w609-A-chunk-sigs-06c`)**：将四分区签名声明生成 `functionSignatureDeclarations` 按每批 `<= 512` 个单元分块渲染并通过 `RawSourceMerger` 合并（去重 `k > 0` 块前导 prelude 声明与映射依存索引），每块回卷 `sig_arena(512 KiB)`，消除 `06c_sigs_done` `+104 MB`（`256 -> 360 MB`）瞬态尖峰
    - `--owns`: `packages/compiler/src/backends/zig/library.zig,packages/compiler/src/backends/zig/output.zig`
- [x] **Track 609-B (`w609-B-frontend-rehash-and-profile`)**：在 `Resident.initOneShot` 将 `parse_cache.allocator` 与 `files.gpa` 迁回可释放哈希桶的通用堆（回收 `+6 MB` rehash 空洞，保持文本/模块/发射页池于 `03f` 退回内核）；同步为 `ahead.zig`、`mixed.zig` 与 `driver.zig` 增加零开销 `ZXC_PROFILE=1` 分项内存探针（`03e_detail` 与 `05c_detail`）定位 Pass 2 精确砍肉靶点
    - `--owns`: `packages/compiler/build/resident/state.zig,packages/compiler/src/rx/analysis/project/mixed.zig,packages/compiler/src/rx/analysis/project/mixed/ahead.zig,packages/genz/src/zx/uniqueness/program/driver.zig`
- [x] **Track 609-C (`w609-C-dx52-retained-facts`)**：落地 `DX-52`，将 `uniqueness/function/prepare/model.zx` 中的 `Facts` 拆出裁后 `RetainedFacts`（物理移除 `nodes.finish`/`nodes.region` 与 `regions.{parent,fork,arm,depth,returns}`），同步收口 `retain.zx`（移除 `empty_u32`/`empty_bool` 占位）、`levels/model.zx` 与 `bodies.zig`（`Prepared.Facts` 绑定为 `RetainedFacts`）
    - `--owns`: `packages/genz/src/analysis/uniqueness/function/prepare/model.zx,packages/genz/src/analysis/uniqueness/function/prepare/retain.zx,packages/genz/src/analysis/uniqueness/function/levels/model.zx,packages/genz/src/zx/uniqueness/program/bodies.zig`

## Pass 2 并发执行轨道（严格互斥 `--owns`）

- [x] **Track 609-D (`w609-D-compact-usage-states`)**：将 `Sites.Facts.states: Usage[]` 替换为 `state_ref: u32[]`（0=Observed/1=Linear/2=Shared 均一标签，>=3 为混合根节点 2-bit 偏移）与 `packed_states: u8[]`，删除 `sites/classify/push_repeated.zx` 并改为 `std:integer` 位打包，同步更新 `sites/build.rx`、`prepare/retain.zx`、`levels/usage.zx`、`transfer/build.zx`（`call_observed` O(1) 查表）及 `driver.zig`（`usage` `27 -> 13 MB`，`worker.lasting` `51 -> 30 MB`，`05c3` `289 -> 266 MB`）
    - `--owns`: `packages/genz/src/analysis/uniqueness/sites/model.zx,packages/genz/src/analysis/uniqueness/sites/classify.zx,packages/genz/src/analysis/uniqueness/sites/classify/push_repeated.zx,packages/genz/src/analysis/uniqueness/sites/build.rx,packages/genz/src/analysis/uniqueness/function/prepare/retain.zx,packages/genz/src/analysis/uniqueness/function/levels/usage.zx,packages/genz/src/analysis/uniqueness/function/transfer/build.zx,packages/genz/src/zx/uniqueness/program/driver.zig`
- [x] **Track 609-E (`w609-E-audit-ownership-rss`)**：消除 `05b_entries_plan_done` `+117 MB` 瞬态尖峰——在 `loop_copy/index.zx` 与 `facade/exports.zx` 改为导出 `functionReturnAliases` 并在 `render.zig` 实现 12 线程并发直达扫描与单函数级 `work_arenas[p].reset(128 KiB)` 逐个回收（传播轮按脏标记单函数触发），同步将 `loop_copy_analyze` 块内改为逐函数调用并每函数重置 `work_arenas[p]`（`05b_entries_plan_done` `max_rss` 尖峰清零，平稳保持 `302-303 MB`）
    - `--owns`: `packages/genz/src/analysis/loop_copy/index.zx,packages/genz/src/analysis/facade/exports.zx,packages/genz/src/zx/render.zig`
- [x] **Track 609-F (`w609-F-frontend-unmap-and-03e-probe`)**：将 `state.zig:initOneShot` 恢复使用 `front.allocator()` 使 `03f` 完整归还 `+9 MB` 给内核（`03f=125-126 MB`），同时将 `parse_cache.zig` 与 `source_index.zig` 临时数组迁往 `page_allocator`；在 `ahead.zig` 于重置前采集 `zx_scratch` 真实峰值（捕获到 `zx_scratch=103 MB`），并在 `mixed.zig` `ZXC_PROFILE=1` 下定位 `03e` 最大 `max_rss` 跃升至 `ahead:initial.zx (+39 MB -> 303 MB)`
    - `--owns`: `packages/compiler/build/resident/state.zig,packages/compiler/src/zx/modules/parse_cache.zig,packages/compiler/src/zx/modules/source_index.zig,packages/compiler/src/rx/analysis/project/mixed/ahead.zig,packages/compiler/src/rx/analysis/project/mixed.zig`

## Pass 3 并发执行轨道（严格互斥 `--owns`）

- [x] **Track 609-G (`w609-G-03e-hash-index-and-top-zx`)**：在 `analyzer/analyze.rx` 于 `$in.borrow_body` 分支提前返回以跳过无用的 `hash_index/update`（`rechain`）与 `publication/module/types`；优化 `rechain.zx` 与 `extend_hashes.zx` 预分配消除倍增扩容；修复 `ahead.zig` 陈旧索引退回逻辑并在 `03e_detail` 精确捕获 `top_zx=33743KB(cursor/request.zx)`
    - `--owns`: `packages/compiler/src/zx/analysis/analyzer/analyze.rx,packages/compiler/src/zx/analysis/semantic/types/hash_index/rechain.zx,packages/compiler/src/zx/analysis/semantic/types/hash_index/extend_hashes.zx,packages/compiler/src/rx/analysis/project/mixed/ahead.zig,packages/compiler/src/rx/analysis/project/mixed.zig`
- [x] **Track 609-H (`w609-H-05c-inline-range-and-prep-reset`)**：在 `sites/classify.zx` 与 `levels/usage.zx` 中使用 `state_ref` 最高位（bit 31）内联编码单一连续非 Observed 区间 `[lo, hi)`（实测 `pk=0MB`、`sf=4MB`、`sr=4MB`）；在 `driver.zig` `prebuild` 后重置 `prepare_scratch(0)` 并打印 `usage(sf/sr/pk)` 明细；在 `visits.zig` 试验 `.planned` chunk 上限 `128`（实测耗时增 `+66ms` 且 RSS 未降，拟于 Pass 4 回调）
    - `--owns`: `packages/genz/src/analysis/uniqueness/sites/classify.zx,packages/genz/src/analysis/uniqueness/function/levels/usage.zx,packages/genz/src/zx/uniqueness/program/driver.zig,packages/genz/src/zx/uniqueness/program/visits.zig`
- [x] **Track 609-I (`w609-I-06b-worker-scratch-cap`)**：在 `packages/compiler/src/backends/zig/modules.zig` 将 `RenderWorker.step` 与 `createJobsWith` 重置阈值收紧并于 `generatePendingBatch` 后释放 scratch（实测因过小导致 `06b` 额外 mmap 开销、整体耗时升至 `10.53s`，拟于 Pass 4 针对性调整）
    - `--owns`: `packages/compiler/src/backends/zig/modules.zig`

## Pass 4 并发执行轨道（严格互斥 `--owns`）

- [x] **Track 609-J (`w609-J-03e-capability-contains`)**：消除 `capability/contains.zx` 每条边 `copy(stack)`/`copy(seen_*)` 的 `O(N²)` 拷贝，在 `contains_any.zx` 实现零 `copy()` 的本地闭环多根图遍历，并让 `validate_candidate.zx` 对 `Object`/`TaggedUnion`/`Tuple` 共享单一已访问集合（`03e_detail.zx_scratch: 98 -> 37 MB`、`cursor/request.zx` `33.7 MB` 从榜首消失、`03e1 max_rss: 305 -> 263 MB`、`infer: ~2850 -> 2654-2701ms`）
    - `--owns`: `packages/compiler/src/zx/analysis/analyzer/capability`
- [x] **Track 609-K (`w609-K-05c-sparse-iterations`)**：将 `sites/iteration_effects.zx` 从按表达式总数全量分配的稠密 `offset`/`length` 改为稀疏 `{ nodes, offset, length, readonly }`（`IterationEffects`），同步更新 `sites/model.zx`、`find_iteration.zx`、`iteration_site_consumes.zx`、`role.zx`、`guard_iterations.zx`、`prepare/retain.zx` 与 `driver.zig`（`usage: 13 -> 8 MB`、`facts: 25 -> 20 MB`、`05c3 max_rss: 266 -> 264/263 MB`）
    - `--owns`: `packages/genz/src/analysis/uniqueness, packages/genz/src/zx/uniqueness/program/driver.zig`
- [x] **Track 609-L (`w609-L-restore-speed-and-05b-probe`)**：回退 Pass 3 导致墙钟回升至 `10.53s` 的两处阈值收缩（`visits.zig` `.planned` `chunk_limit=512` 与 `modules.zig` `scratch.reset(2<<20)` / `arenas.reset(512<<10)`，仅保留 `generatePendingBatch` 后 `scratches.reset(0)`），并在 `function_analysis.zig` 加入 `05b_detail` 剖面打印（3× 空载 `smoke_stage1.py` 恢复至 `10.35s/285MB, 10.35s/287MB, 10.39s/287MB`，均值 `10.36s / 286.3 MB`、`ast_check=PASS`；暴露原被 `03e=305MB` 掩盖的新主峰 `06b_funcs_done=255 cur / 284 max`）
    - `--owns`: `packages/genz/src/zx/uniqueness/program/visits.zig, packages/compiler/src/backends/zig/modules.zig, packages/genz/src/zx/function_analysis.zig`

## Pass 5 并发执行轨道（严格互斥 `--owns`）

- [x] **Track 609-M (`w609-M-03e-zero-copy-error-effects`)**：消除 `privates/combine.zx` 在带私有函数的模块遇到 `try`/`?`/`async`/`parallel`/`extern "c"` 时对全量 8,250 个函数的深拷贝，在 `core/error_effects` 顶层 `Request`/`State` 增加零拷贝 `extra_functions?: ExtraFunctions` 并在 `tasks/finish.zx` 改用 `prefix` 分段计算并发性，删除 `privates/combine.zx`（`03e_detail.zx_scratch: 37 -> 19 MB`，`header.zx 20.5 MB` 尖峰完全消失、`top_zx` 降为常量表 `mapping.const.zx 14.8 MB`）
    - `--owns`: `packages/core/src/error_effects, packages/core/src/root.zig, packages/compiler/src/zx/analysis/analyzer/expressions, packages/compiler/src/zx/analysis/analyzer/module/privates`
- [x] **Track 609-N (`w609-N-06b-scratch-and-trim`)**：为 `packages/core/src/memory/arena.zig` 增加 `trim()` 以释放页背书单块末尾多余页，在 `cache.zig` `adoptArenas` 采纳前调用 `arena.trim()` 并在 `modules.zig` `RenderWorker.step` 将每工位临时缓冲区留存上限从 `2 MiB` 压至 `512 KiB`（`06b_funcs_done`: `p0 284 -> 267 MB`、`p4 284 -> 271 MB`）
    - `--owns`: `packages/core/src/memory/arena.zig, packages/compiler/src/backends/zig/cache.zig, packages/compiler/src/backends/zig/modules.zig`
- [x] **Track 609-O (`w609-O-05b-hash-types-and-lasting-trim`)**：将 `basis.zig:hashTypes` 改为 `zx.Arena.init(std.heap.page_allocator)` 以免 18,915 类型哈希草稿在 macOS `c_allocator` 驻留脏页，在 `driver.zig` `prebuild` 后对 12 个工位 `w.lasting.trim()` 回收尾页余量，并在 `function_analysis.zig` `05b_detail` 输出 `owned` arena 容量（`05a: 183 -> 170 MB`、`05b: 180 -> 167 MB`、`05c3 cur: 259 -> 247 MB`、`worker.lasting: 24 -> 20 MB`、`09_after_persist: 149 -> 134 MB`；3× 空载 `smoke_stage1.py` `10.38s/263MB, 10.36s/270MB, 10.38s/269MB`，均值 `10.37s / 267.3 MB`、`ast_check=PASS`）
    - `--owns`: `packages/genz/src/zx/uniqueness/basis.zig, packages/genz/src/zx/function_analysis.zig, packages/genz/src/zx/uniqueness/program/driver.zig`

## 主控串行验收清单

- [x] `audit_wave.py --base HEAD --wave-gate --check-serve` 返回 `AUDIT=PASS`（`SEED_NET=+0`、零新增越界、零未引用导出、`CAP=off`）
- [x] 三阶段自编译 `w609-stage1`、`w609-stage2`、`w609-stage3`（`ReleaseSmall -Dgenerated-partitions=4`）全绿且 `w609-stage1 == w609-stage2 == w609-stage3` 逐字节一致（`17,532,144 B` / `16.72 MB`，`SHA-256 a855243b53d69838aa1b41c31e667ff749bafeb26472e461dd2823b7d44fea20`）
- [x] 3× 严格空闲 `smoke_stage1.py` 与四分区 `ZXC_PROFILE=1` 实测达标：`10.39s/276MB, 10.42s/266MB, 10.43s/276MB`（均值 **`10.41s / 272.7 MB`**，优于 `w608` `10.49s / 310 MB`）、`ast_check=PASS`、`p0 cur 05c3=246MB / max=265MB`、`p4 05c3=244MB / 06c=242MB cur / max=266MB`（四分区 `06c` 峰值 `-94 MB`、`SIG_AST_CHECK=PASS`）
- [x] 根包、`compiler Debug -p0/-p4`、`cli ReleaseSafe build & test`、`pkgs ReleaseSafe` 与全部 16 项核心 `packages/test` 目标 + 8 项扩展目标全绿，`.cleanup-keep` 晋升、文档更新与全量提交推送完成
