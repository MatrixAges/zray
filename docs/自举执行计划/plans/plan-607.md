# Plan 607: `RSS-1b` — 消除前端 `02a -> 03d -> 03e` 重叠尖峰与 `05b` `auditOwnership` 瞬时洪峰（零耗时退化）

> **关联任务**：[todos_self_hosted.md](../../todos_self_hosted.md) `RSS-1b`（独立执行方案：[zx_rss_optimal_execution_plan.md](../../zx_rss_optimal_execution_plan.md) §3.2）+ `05b` `loop_copy` 所有权审计分块回卷修复
> **基线 `stage0`**：`.zig-cache/verification-tmp/w606-stage3/bin/zxc-bootstrap`（`16.66 MB` / `17,465,840 B`, SHA-256 `1c46b825d6241950e8054e3218a493c0397e69a674af4402e207dd3770282760`；3× 空载 `smoke_stage1.py` avg **`10.52s / 428 MB`**；直跑 `ZXC_PROFILE=1` `02a=286MB(note=208MB)`、`03d max=396MB`、`03e max=415MB(analyzed.arena=172->59MB)`、`05b_entries_plan_done max=427MB(+183MB)`，全程 `10.44s / 427 MB`）

## 目标与硬约束

1. 在 `02a` 扫图与 `03b` 签名期，对一次性全量编译（`bulk_syntax`）启用 `omit_bodies` 仅解析头部与签名、`03b_sigs_done` 完成签名提取后立即释放 `SyntaxChunk`，使 `03d` RX 求解期间不再背负 `208 MB` 函数体语法树。
2. 清理 `03e` `analyzed.arena` 中误落入长寿命 arena 的短命索引、RX 分区/状态图与签名 publish 临时对象，并将 `fn_contexts`/`context_default_fns`/`listener_dispatchers` 等 `mixed` 瞬时映射移入 `backing`，压低 `03e` 峰值并彻底控制 `00 -> 03f <= 240 MB`。
3. 修复 `packages/genz/src/zx/render.zig` `loop_copy.analyzeFromAnalysis`（`05b_entries_plan_done`）12 线程无回卷导致的 `+183 MB`（`427 MB`）瞬时洪峰：缩小分块粒度并对每块即时复制保留结果 + `work_arenas[p].reset(256 KiB)` 回卷。
4. **零耗时退化硬红线**：3× 空载 `smoke_stage1.py` 平均墙钟必须 `<= 10.52s`（只快不慢）。

## 并发执行轨道（严格互斥 `--owns`）

- [x] **Track A (`w607-tA-header-only-parser`)**：前端 `omit_bodies` 仅头部/签名解析模式
    - `--owns`: `packages/compiler/src/zx/frontend`
    - 要点：
        1. `storage.zx` 为 `Request` 增加 `omit_bodies?: bool`。
        2. 新增 `parser/program/skip_brace_block.zx`（`<= 60L`，`snake_case`）在 lexed token 流上按 `{`/`}` 深度 O(N) 跳过函数体（遇到 `Eof` 返回 `matched: false`）。
        3. 将 `omit_bodies: bool` 透传至 `program.rx`、`pre_private.zx`、`post_private.zx`、`parse_body.zx` 与 `private/{model,parse,parse_one,parse_body}.zx`；命中且配对成功时推入 1 个空 `Block` 占位并跳过语句/表达式循环（未匹配时回退常规路径保留精确诊断，`diagnostic.zx` 照常捕获尾随多余 token）。
        4. `parse.zig` 在 `Mode` 增加 `.header` 并导出 `parseHeaderModuleSplit(...)`（设置 `.omit_tokens = true`、`.omit_comments = true`、`.omit_bodies = true`）。

- [x] **Track B (`w607-tB-frontend-cache-arena`)**：`ParseCache` 分层头部预取、post-`03b` 语法释放与 `analyzed.arena` 瘦身
    - `--owns`: `packages/compiler/src/zx/modules,packages/compiler/src/zx/analysis/analyzer/host,packages/compiler/src/zx/analysis/semantic/merging,packages/compiler/src/rx/analysis`
    - 要点：
        1. `parse_cache.zig` 在 `Entry`/`Work` 增加 `header_only: bool` 与 `prefetchSubsetHeaders`，`bulk_syntax` 头部预取走 `parseHeaderModuleSplit`；全量分析命中 `header_only` 时自动重解完整体，直接 `getModule` 视为未命中重解；`source_graph/collect.zig` `Scan.prefetchRows` 改调 `prefetchSubsetHeaders`。
        2. `project.zig`：在 `Derivation.index()`（`03b_sigs_done` 之后）于一次性模式下立即执行 `self.cache.releaseSyntax()` 释放全部头部 `SyntaxChunk`；在 `InferencePhase.State.normalize()` 使用局部 `backing` 临时 arena 执行 `RxPartitionProjectSources`（仅把存活字符串迁入 `self.allocator`）。
        3. `link/types.zig`、`semantic/merging/commit.zig`、`link/source/workflow/host.zig` 增加 `index_allocator`；`mixed/state.zig` 与 `mixed.zig` 将 `base_index`、6 组 `mixed` 瞬时表移入 `backing` 并对称 `deinit`，预先 `functions.reserve` 避免 15 列扩容泄露，并核实 `mixed/zx.zig:releaseSyntax` 对 0 索引安全。
        4. `source_signature.zig`、`analysis/analyzer/host/root.zig` 与 `modules/project/load/host.zig` 将 `publish`/`Generated.analyze` 临时产物隔离至局部/工作 arena（新增 `constantRowsOwned` 仅深拷结果），并核查 `project.sig_arena` 逐模块按需回卷。

- [x] **Track C (`w607-tC-loop-copy-chunk-reset`)**：`05b` `loop_copy` 所有权审计分块即回卷
    - `--owns`: `packages/genz/src/zx/render.zig`
    - 要点：
        1. `loop_copy.analyzeFromAnalysis` 将 `chunk_size` 调为 `@max(8, @min(32, ...))`。
        2. 为 12 个 worker 分别配置可回卷工作池 `work_arenas: [12]zx.Arena`（执行 `exports.loop_copy_analyze`）与长期结果池 `kept_arenas: [12]std.heap.ArenaAllocator`。
        3. 仅当 `chunk_warnings.len != 0` 时深拷到 `kept_arenas[p]`，并在每块结束后当场执行 `self.work_arenas[p].reset(256 << 10)`。

## Pass 1 实测复盘与 Pass 2 调整计划

- Pass 1 已通过 `w607-stage2 == w607-stage3` 字节一致验证：`02a->03d` 峰值骤降 `-189 MB`（`396 -> 207 MB`），`03e` 峰值降 `-119 MB`（`415 -> 296 MB`，`analyzed.arena` 从 `172 MB` 降至 `98 MB`）；但触发两项重规划门槛：
    1. `05b_entries_plan_done` 仍跳峰 `+183 MB`（`247 -> 430 MB`）：经根因定位并非 `loop_copy`（`ownership_audit_io == null`），而是 `Cache.saveMemoFor -> Memo.save -> uniqueness_memo_write` 在序列化 29 MB uniqueness memo 时于单 arena 内嵌套 `bytes.join`/`bytes.repeat` 并额外 `dupe` 导致；改为纯 ZX 零碎分配按 256 行分块流式写入磁盘，彻底消除 `+183 MB` 洪峰并提速 `~120 ms`。
    2. 3× 空载 `smoke_stage1.py` 墙钟由 `10.52s` 增至 `10.72s`（`+0.20s`，`03e` 重解析 `+221..279ms` 且 `03e max=296 MB`）：通过保留无函数体 `.zx` 文件解析结果、`ParseCache` 复用单线程/worker scratch 且跳过同文本 `Sha256`、调整 `SyntaxChunk` 分片大小、移除 `ahead.zig` 全局自旋锁并调优批窗口大小，消除耗时回退并把 `03e max_rss` 进一步压至 `<= 245 MB`。

### Pass 2 并发执行轨道（严格互斥 `--owns`）

- [x] **Track P2-A (`w607-p2A-memo-stream-genz`)**：`uniqueness_memo` 零碎分配分块序列化与流式写出接口（并移除 `ranges.zx` 悬空栈指针）
    - `--owns`: `packages/genz/src/analysis/uniqueness/memo/disk/write,packages/genz/src/analysis/facade/exports.zx,packages/genz/src/zx/uniqueness/memo.zig`
- [x] **Track P2-B (`w607-p2B-cache-stream-write`)**：`GenerationCacheEnvelope` 支持显式 `payload_size` 与 `Storage.writeMemo` 流式落盘
    - `--owns`: `packages/compiler/src/backends/zig/cache/envelope/model.zx,packages/compiler/src/backends/zig/cache/envelope/frame.rx,packages/compiler/src/backends/zig/cache.zig`
- [x] **Track P2-C (`w607-p2C-frontend-speed-rss`)**：`ParseCache` scratch/digest 复用、无函数体文件跨阶段保留与 `ahead` 去锁调优（实测 `05b` 归零，但暴露 `06_types_done=378MB` 与 `03e +203ms`）
    - `--owns`: `packages/compiler/src/zx/frontend/parse.zig,packages/compiler/src/zx/modules/parse_cache.zig,packages/compiler/src/rx/analysis/project.zig,packages/compiler/src/rx/analysis/project/mixed.zig,packages/compiler/src/rx/analysis/project/mixed/ahead.zig,packages/compiler/src/rx/analysis/project/mixed/schedule/preview.zx`

## Pass 2 实测复盘与 Pass 3 调整计划

- Pass 2 `w607-stage1 == w607-stage2 == w607-stage3` 字节一致且温缓存复用正常，`05b_entries_plan_done` 洪峰彻底消除（`max_rss` 维持 `322 MB`，较 Pass 1 降 `-108 MB`）；但暴露两点：
    1. `06_types_done`（`Generated.renderPureSlices`）成为新全局峰值（`223 -> 378 MB`，`+155 MB`），因一次性将约 22,000 个类型声明行喂给未分块且未 reset 的 `selectedChunks`。
    2. Pass 2 中将 `ahead.arenas` 改为 `page_allocator`、`preview.zx` 缩半批宽及 `full_chunk_limit = 4` 使 `03e` 慢了 `+203 ms`，且保留无函数体文件推高 `03c/03d` `+19 MB`；同时 `02a/03e` 主干词法 `boundary/scan.rx` 对无反引号文件仍逐字节 `reduce(tick)`，可按无反引号快速路分流至既有 64B SIMD 词法 `lexer/scan` 大幅降耗。

### Pass 3 并发执行轨道（严格互斥 `--owns`）

- [x] **Track P3-A (`w607-p3A-render-slices-chunk`)**：`Generated.renderPureSlices` 按 256 行分块渲染并即时 `arena.reset(512 KiB)`，消除 `06_types_done` `+155 MB` 尖峰
    - `--owns`: `packages/genz/src/render.zig`
- [x] **Track P3-B (`w607-p3B-simd-lexer-fast-path`)**：`parser/templates/boundary/scan.rx` 对无反引号源码分流至 `@/zx/frontend/lexer/scan`（64B SIMD），`current.zx` 兼容空 `token_templates`
    - `--owns`: `packages/compiler/src/zx/frontend/parser/templates/boundary,packages/compiler/src/zx/frontend/parser/expressions/state/current.zx`
- [x] **Track P3-C (`w607-p3C-revert-slow-p2c-knobs`)**：回退拖慢 `03e` 与推高 `03c/03d` 的 P2-C 旋钮，保留无锁 `smp_allocator`、`worker_scratches`/`single_scratch` 复用、`header_chunk_limit = 64` 与 `releaseWindow`
    - `--owns`: `packages/compiler/src/zx/frontend/parse.zig,packages/compiler/src/zx/modules/parse_cache.zig,packages/compiler/src/rx/analysis/project.zig,packages/compiler/src/rx/analysis/project/mixed/ahead.zig,packages/compiler/src/rx/analysis/project/mixed/schedule/preview.zx`

### Pass 4 并发执行轨道（严格互斥 `--owns`）

- [x] **Track P4-A (`w607-p4A-emit-batch-rss`)**：收缩 `06b_funcs_done` 峰值内存（目标 `<= 330 MB`）：`modules.zig` 将 `RenderWorker` `scratch.reset` 调至 `512 << 10`、`batch_size` 调至 `512`；`library.zig` 将 `EntryTask.step` / 单线程循环 / `publishBacked` `scratch.reset` 均调至 `1 << 20`
    - `--owns`: `packages/compiler/src/backends/zig/modules.zig,packages/compiler/src/backends/zig/library.zig`
- [x] **Track P4-B (`w607-p4B-03e-reparse-fastpath`)**：补平 `03e` `+0.03s` 耗时余量（目标 3× 空闲 smoke `<= 10.52s`）：`parse.zig` 将 `scratch_limit` 调为 `512 << 10`；`parse_cache.zig` 为 `prefetchSlice` 增加直接快速重水合路径且净增严格控制在 `<= +48` 行；`ahead.zig` 允许 2–3 个 `.zx` 模块层提前预取
    - `--owns`: `packages/compiler/src/zx/frontend/parse.zig,packages/compiler/src/zx/modules/parse_cache.zig,packages/compiler/src/rx/analysis/project/mixed/ahead.zig`

### Pass 5 并发执行轨道（严格互斥 `--owns`）

- [x] **Track P5-A (`w607-p5A-emit-tuning-memo-order`)**：先保存并释放 `loaded` memo（`-34 MB`）再执行 `auditOwnershipFromAnalysis`，消除 `05b` 并发内存重叠；并将 `modules.zig`/`library.zig` 批大小与 scratch 回退至兼顾零降速的甜点（`cached batch_size=4096`、`uncached batch_size=2048`、`RenderWorker 1 MiB`、`library 2 MiB`）
    - `--owns`: `packages/compiler/src/backends/zig/library.zig,packages/compiler/src/backends/zig/modules.zig`
- [x] **Track P5-B (`w607-p5B-loop-copy-rss`)**：`packages/genz/src/zx/render.zig` 将 `loop_copy_return_aliases` 隔离到短命页池并仅深拷贝最终小切片，工作块 `chunk_size` 收紧至 `2`、`work_arenas` 回卷至 `128 KiB`，严格保持 `git diff --numstat HEAD <= +48` 行
    - `--owns`: `packages/genz/src/zx/render.zig`

### Pass 6 并发执行轨道（严格互斥 `--owns`）

- [x] **Track P6-A (`w607-p6A-fast-pointer-and-batch`)**：`parse_cache.zig` `prefetchInto` 增加指针长度短路且净增保持 `<= +48`；`modules.zig` cached `batch_size=8192`、`RenderWorker 2 MiB`；`library.zig` scratch `4 MiB` 抹平 `+45ms` 余量
    - `--owns`: `packages/compiler/src/zx/modules/parse_cache.zig,packages/compiler/src/backends/zig/modules.zig,packages/compiler/src/backends/zig/library.zig`
- [x] **Track P6-B (`w607-p6B-loop-copy-chunk8`)**：`packages/genz/src/zx/render.zig` 将 `loop_copy` `chunk_size` 调至 `8`、`work_arenas` 回卷调至 `256 KiB` 并保持净增 `<= +48`
    - `--owns`: `packages/genz/src/zx/render.zig`

## 主控串行验收清单

- [x] `audit_wave.py --base HEAD --wave-gate --check-serve` 返回 `AUDIT=PASS`（`.zx/.rx <= 360L`、零新增越界、零未引用导出）
- [x] 三阶段自编译 `w607-stage1`、`w607-stage2`、`w607-stage3`（`ReleaseSmall -Dgenerated-partitions=4`）全绿且 `w607-stage2 == w607-stage3` 逐字节一致
- [x] 3× 严格空闲 `smoke_stage1.py` + `ZXC_PROFILE=1` A/B 实测达标：`00 -> 03f <= 240 MB`、`05b` 尖峰消除、全局 `max_rss <= ~330 MB`，且 **avg 墙钟 `<= 10.52s`**、`ast_check=PASS`
- [x] `compiler Debug -p0/-p4`、`cli ReleaseSafe test`、`pkgs ReleaseSafe` 与 `packages/test` 全部 14 个目标全绿
- [x] `.cleanup-keep` 晋升、`clean_build_artifacts.py --apply`、文档同步更新与全量提交推送完成
