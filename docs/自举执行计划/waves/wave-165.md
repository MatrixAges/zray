# Wave 165：Stage 2B 峰值 RSS 破 515 MB 封关、零 Zig 旁路收口与三阶段固定点

- **阶段**：Carbon 诊断整改期（`Stage 2B` 全量完结；固定 `stage0` 已刷新至 `.zig-cache/verification-tmp/stage2b-clean-stage2/bin/zxc-bootstrap`）
- **基线**：`master@3bf497457`

## 1. 核心交付（严格零 `.zx`/`.rx` -> Zig 旁路）

1. **`06_types_done` `+100 MB` 瞬时峰值清零与类型构建原地化**：
    - `packages/genz/src/analysis/types/state/{model,construct,construct/{initial,step,selected}}.zx`：将 `state_claimed`/`view_claimed` 收敛为 `BuildState` 原地变更。
    - `packages/compiler/src/backends/zig/output.zig`：在调用 `renderDeclarationSlices` 前独立划出按页回收的 `TypeShardsPrepare` `page_allocator` Arena，彻底消除了此前 `06_types_done` `+100 MB` 瞬时堆高（`632 MB -> 511 MB`）。
    - 物理删除零引用死文件 `packages/compiler/src/backends/zig/output/type_shards/source/render_decls.zx` 并清理 `source/model.zx`。
2. **`04_prepare_done`、`06b_funcs_done`、`09_persist` 并行化与冷路径去冗余**：
    - `packages/genz/src/zx/render.zig`：对 `prepareWithWorkspace`（`InlinePrepare`）按最多 12 线程（`zx.parallel.spread`）并行生成各模块草稿并由 `page_allocator` 分 worker 持有，确定性顺序合入 `InlinePublish`（`04_prepare_done` `220 ms -> 45 ms`，**`4.9x` 提速**）。
    - `packages/compiler/src/backends/zig/cache.zig`：为 `Storage` 增加一次性 `empty_disk: *std.atomic.Value(bool)` 检测，冷构建目录为空时跳过 `3,784` 次 `GenerationCachePath` facade 调用与 `openat` 系统调用（写入时清除）。
    - `packages/compiler/src/backends/zig/modules.zig` + `function_sources/updates/commit.zx`：`scanSourceCalls` 改为确定性并行扫描并按 `0..group_has_call.len` 顺序归并（`48 ms -> 6 ms`）、`commit.zx` 改为开放定址哈希查找、批次大小扩至 `512` 并切 `page_allocator`。
    - `packages/compiler/build/{shared_generation,resident/state}.zig` + `packages/compiler/src/backends/zig/library.zig`：`workspace`、`emissionAllocator`、`loadMemoFor`/`saveMemoFor`、`entry_scratch` 等一次性大缓冲切至 `page_allocator`，并提前异步启动 `cache.startWriting()`（`09_after_persist` `216 ms -> 5 ms`）。
    - `packages/genz/src/node/blocks.zig`：4 KiB 栈上 `BufferFirstAllocator` 兜底惰性 Arena。
3. **`03_infer_done`、`Uniqueness` 热循环与 `ParseCache` 内存生命周期优化**：
    - `packages/compiler/src/zx/frontend/parse.zig`、`packages/compiler/src/zx/modules/parse_cache.zig`、`packages/compiler/src/rx/analysis/project.zig`：通过 `Retention.Retained(Syntax)` 保留 `owned_source` 于 `syntax_arena`、提前 `releaseUnreachableSyntax()`，并将 `mixed/schedule/preview.zx` batch 上限调整为 `workers * 2`（消除高 RSS 尖峰并减少 batch 次数 `472 -> 252`）、`StepScratch.initial_limit` 升至 `512 KiB`、`expression_program/compile.rx` 与 `flow_compile.zig` 短路空 `type_delta` 并延迟分配 `TypeStorage`。
    - `packages/genz/src/analysis/uniqueness/{sites/*,function/**}` + `packages/genz/src/zx/uniqueness/{ahead,identity,root,work,program/{driver,visits}}.zig`：落地 `sites/` 哈希帧去重（新增 `grow_buckets.zx`/`hash_frame.zx`/`record_frame.zx`/`same_frame.zx`）、打平 `Carried`、消除 `demand/growth.zx`/`levels/growth/sort.zx`/`outputs.zx` 二次平移与 COW 克隆、`identity.zig` per-worker `page_allocator`、解耦 `cold_memo` 与 `preloaded`、设 `Ring.max_threads = 10` / `capacity = 256` / `keptBytes = 64 MiB`，全部运行经正常 `.rx` 协议与 `Updates.commit` 执行（无手写 Zig 旁路）。
    - 依 [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) 修订 `docs/todos_diagnosis.md` 第 193 行，并更新 `AGENTS.md` / `skills/swarm-orchestrator/SKILL.md` / `docs/user_request.log`（区分用户手动 `/goal` 无限制与 `relay_goal_session.py` 接力限制）。

## 2. 实测指标、不动点与审计门禁（`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 指标                             | 基线（`wave164`） | 本波实测（`stage2b-clean-stage2`，四轮冷跑）                          | 变化幅度                          | 门禁               |
| -------------------------------- | ----------------- | --------------------------------------------------------------------- | --------------------------------- | ------------------ |
| 峰值 RSS (`max_rss`)             | `651 MB`          | **`507–515 MB`**（`ZXC_PROFILE=1` `511.2 MB` / footprint `506.5 MB`） | **`-136 to -144 MB`**             | `<= 1,200 MB` PASS |
| 墙钟耗时 (`wall`)                | `10.61s`          | **`8.45s–8.47s`**（`ZXC_PROFILE=1` `8.09s`）                          | **`-2.14 to -2.16s`**             | `<= 12.00s` PASS   |
| 生成耗时 (`emit`)                | `5,301 ms`        | **`4,463–4,498 ms`**（`05c=3,223ms`, `06b=786ms`）                    | **`-803 to -838 ms`**             | `PARITY_EXACT`     |
| 推断耗时 (`infer`)               | `3,251 ms`        | **`3,080–3,103 ms`**                                                  | `-148 to -171 ms`                 | PASS               |
| 二进制体积 (`bin`)               | `12.38 MB`        | **`12.39 MB`**                                                        | `+0.01 MB`                        | `<= 13.00 MB` PASS |
| 热态增量 (`populated out+cache`) | `48 ms / 28 MB`   | **`46 ms` / `29.3 MB`**（`27.5 MB` footprint）                        | `176x` wall / `17.4x` RSS vs 冷跑 | 实测对比           |

- **三阶段自编译不动点**：`stage1 == stage2 == stage3`（SHA-256 `4257bc9fc4a8349655ff726e3d725b6849c54bf82e9f02616648a08d932adae1`）。
- **5 清单逐字节等价**：`main`（3,874 文件）、`execution`（3,963 文件）、`growth`（132 文件）、`collections`（77 文件）、`host`（222 文件），共 **`8,268` 文件零差异**（`PARITY_EXACT`）。
- **Tier 1 关键与全包验证**：`packages/compiler` `zig build test`、`packages/test`（`test-type-validation`、`test-persistent-cache`、`test-semantic-cache`、`test-library-link`、`test-verification`，均使用干净 `stage1` `-j4`）全绿通过。
- **治理与审计门禁**（登记必填项）：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS POW=EXEMPT(diagnosis)`
    - 总 Zig 净增删行：`+655 / -218`（`PROD_ZIG NET=+437`）| 单文件最大 Zig 净增：`+141`（`packages/compiler/src/backends/zig/modules.zig`）| `seed Zig 净变`：`+0`
    - `EFF_RX_ZX=+222`（`+613/-391`，`new_files=4`，`unref=0`，`micro_wrap=0`）；`bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=+0`, `diff_check=ok`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`
    - `check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`
- **固定引导器刷新**：`.zig-cache/.cleanup-keep` 第 1 行已刷新为 `.zig-cache/verification-tmp/stage2b-clean-stage2/bin/zxc-bootstrap`（保留第 2 行 `wave146-stage2` 参考基线）。
