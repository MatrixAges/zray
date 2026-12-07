# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** Part 2，余 `Phase B2` 达标收口、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 1 Tier 1 `stage1` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap`：**`wall = 7.16s`（编译后首次冷缺页 `8.14s`） / `max_rss = 504 MB`（`503–504 MB`，较 `562 MB` -58 to -59 MB） / `bin = 11.20 MB`（较 `12.50 MB` -1.30 MB）** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1`（空 `/tmp` `out+cache`）：`wall = 6.84s`（`-0.37s`）、`user = 29.28s`（`-2.27s`）、retired insns `435.86B`（`-28.1B / -6.0%`）、`max_rss = 501 MB`（`525,942,784 B`）；`02a_prefetch_done = +212 MB (note=107 MB)`（`-81 MB`）、`03e_compile_done = +455 MB`（`-113 MB`）、`03_infer_done note=93 MB`、`03f_compact_done note=32 MB`、`05c_uniqueness_done = +501 MB / 2,082 ms`。

## 2. 本波已完结项（`100x Phase B2` Part 1）

1. **Pilot 1（BFS 边界并行预取与 `ModuleResult.Indexed` 去 per-module Arena + `03a..03e` 探针）**：
    - `source_graph` 从全量预解析全部 `.zx` 源码改为按 BFS 层边界并行 `prefetchRows`，`ModuleResult.Indexed` 去掉每模块独立 `ArenaAllocator`，`parse_cache` 仅在出错路径建诊断 arena，`generate_parser` 一次性运行改用 `page_allocator`；`02a_prefetch_done` 从 `+293 MB` 降至 `+212 MB`（`note=107 MB`）。
2. **Pilot 2（`SourceLinkPublication` scratch 泄漏 & `FunctionStorage.reserve` 翻倍 Bug 修复 + `mixed` 批/调度 arena 隔离）**：
    - 在 `external_table/storage.zig` 与 `function_table/storage.zig` 新增 `publishRowCopied` / `publishColumnsCopied` 深拷贝语义表，将 `SourceLinkPublication` 的 `generated.executeCanonical` 移入局部 `exec_scratch`，并修复 `storage.reserve(owner.*, first + count)` 误传总量为 `count`；隔离 `Transaction.execute` 批/调度 scratch 与 `ahead.items` 分配器，并新增 `03f_compact_done` 实测（`93 MB -> 32 MB`）。
3. **Pilot 3（并发 `Analyzer` 解除每模块 `item.scratch` 持有与 `rx/analysis/program` 归还 OS 页）**：
    - 解耦 `Analyzer` `type_suffix` 借用与 `AnalysisPublishModule` `borrow_body`（`retain_body_scratch: bool`），使 `mixed/ahead.zig` 每个工作线程仅复用单个 `zx_scratch`（`256 KB` 上限）和 `check_scratch`（`64 KB` 上限）按模块复位；`program.zig` `scratch_backing` 改用 `page_allocator`；`03e_compile_done` 峰值由 `+539 MB` 骤降至 `+455 MB`（较基线 `+568 MB` 累计 `-113 MB`）。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 2）

1. **直接切入 `05c_uniqueness_done`（现为第一峰值 `+501 MB` 与第一耗时热点 `2,082 ms`）+ 提前释放前端/推断残余占用**：
    - 核查为何在 `releaseSyntax()` (`107 MB`) 已运行且 `compact_arena = 32 MB` 之后，`05c_uniqueness` 仍把总峰值推至 `+501 MB` 并耗时 `2,082 ms`；检查 `01_inputs` / `resident.files` / `source_graph` 在 `03_infer` 与 `emit` 之间的未释放占用，继续向冷态 `max_rss <= 150 MB -> <= 10–30 MB` 与冷墙钟压缩推进（保持“先小切片试点再扩面”、严格分离性能波与功能波）。
2. **后续主线（按前置顺序推进）**：`Phase B2` 达标收口 -> `Phase C1+C2`（模块级冷/热诚实下限与二进制增量 IR 缓存）-> `S4-A2b` -> `S4-B1` -> `S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/child_process/allocation.zig` 与 `fs/metadata_test.zig` 在完整 `test-standard-resources` 中预存编译失败（留待 `S4-D4` 清零）。
