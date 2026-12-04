# Wave 150 收口记录（`W2a` 24B 无头 `ZxSlice(T)` + `rx/analysis` & `zx/modules` 自举 + Tier 2 里程碑）

- **日期**：2026-12-04
- **基线**：`master@f652ea043`
- **验收等级**：**Tier 2 里程碑全验**（清缓存 3 阶段自编译 `stage0 -> stage1 -> stage2 == stage3` + 5 清单 `11,929` 文件逐字节对照 + 静机 3 轮交错冷 `main.json` 基准 + 全量 `packages/test` Batches A–D + `packages/{core,dsl,pkgs,cli}`）

## 1. 核心交付

1. **Track 1 — `W2a` (`S2-A1`) 24B 无头 `ZxSlice(T)` 与 `zxReserveExclusive`**：
    - 废除堆上负偏移 `ZxHeader`、`.storage` 包装及 `zxRetract`，统一生成 24B 无头 `ZxSlice(T)`（`ptr: [*]T = @as([]T, &.{}).ptr, len: usize = 0, cap: usize = 0`，兼容 Zig `0.17.1` `std.mem.zeroInit`；`cap == 0` 表示借用/共享、`len < cap` 走独占快路径）。
    - `zxReserveExclusive` 升级为 `1.5x` 增长因子，独占时先尝试 `allocator.remap`，失败再 `alloc + @memcpy + free`；共享时仅拷贝有效前缀不释放旧缓冲。
    - 在 `packages/core/src/{columns,facade_view}.zig` 与 `packages/genz/src/zx/{auxiliary,members,value_call/locals}.zig` 保留 `stage0`（`items`/`storage`）与 `stage1`（`ptr`/`len`/`cap`）`comptime` 双布局兼容桥。
    - 修复预存缺陷 `packages/genz/src/analysis/uniqueness/sites/before.zx`：普通观察边在 `seen < nodes.time[consumer]` 时补充校验 `other_parent == max_u32 || nodes.finish[other_parent] <= nodes.time[consumer]`，消除内联 `borrow(values)` 后 `read_overlap.zx` 的原地 `std.mem.reverse` 竞态。
    - 同步更新 `packages/test` 中 pre-W2a `.exclusive` 断言（`bytes_index/compile.zig`、`u64_map/compile.zig` 等）。
2. **Track 2 — `packages/compiler/src/rx/analysis/` 自举迁移**：
    - 将表达式校验、控制流遍历、混合项目 RX 调度与 Store 引用逻辑吸收至既有 `generated_rx_analysis_facade` / `generated_execution_rx_facade`，物理删除 `expression/check.zig`、`flow_compile/traversal.zig`、`project/mixed/rx.zig`、`store/references.zig`。
    - `packages/compiler/src/rx/analysis/project/flow.zig` 采用双槽 `lengths: [2]Lengths` 交替刷新，消除 `pending.saved` 跨 `refineFlowCase -> descend.zx` 指针别名覆盖。
3. **Track 3 — `packages/compiler/src/zx/{modules,ir}/` 自举迁移**：
    - 将 `semantic_cache/compiled_context.zig` 及绑定/签名/编译上下文加载吸收至既有前端 facade，物理删除 `semantic_cache/compiled_context.zig`；`compiled/host/root.zig` 使用显式 `@fromBackingInt` 构造消除列表示类型不兼容。

## 2. 门禁与量化审计

- `git diff --check`：**PASS**
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**
- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`：**`AUDIT=PASS POW=PASS`**
    - **总 Zig 净删行**：`-1,023`（`+1,422 / -2,445`，`RATIO=0.5816`，`FILES_ZIG=47`）
    - **整文件物理删除（`DEL_FILES`）**：`5`（`rx/analysis/expression/check.zig`、`rx/analysis/flow_compile/traversal.zig`、`rx/analysis/project/mixed/rx.zig`、`rx/analysis/store/references.zig`、`zx/modules/semantic_cache/compiled_context.zig`）
    - **单文件最大 Zig 净增**：`+39`（`packages/compiler/src/rx/analysis/project/flow.zig`，`CAP <= 50`）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX**：`+968`（`eff +2,492 / -1,524`，`new_files=29`，`unref=0`，`micro_wrap=0`）
    - **治理指标**：`ptrCast=-22 (+2/-24)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-2`、`entries=+0`、`prot_empty=True`、`serve_procs=0`
- 格式化与静态检查：`204/204` `.rx`/`.zx` 通过 `zxc fmt --check` & `zxc lint`；`50/50` `.zig` 通过 `zig ast-check`。

## 3. Tier 2 三阶段自编译与性能基准

- **三阶段自编译不动点（`ReleaseSmall -Dgenerated-partitions=4`，`ZXC_RESIDENT_GENERATOR=0`）**：
    - `w150-stage1`（`24/24`, `53s`）→ `STAGE1_SMOKE=PASS`（`9.0s`）
    - Clean-cache `wave150-stage2`（`24/24`, `57s`）== `wave150-stage3`（`24/24`, `57s`）
    - **精确二进制 SHA-256**：`b5c8dd9c3671cd98d90047705ea05ded5a0626be3291319ea4a4faf91ae9e256`（已钉选于 `.zig-cache/verification-tmp/wave150-stage2/bin/zxc-bootstrap` 并登记至 `.zig-cache/.cleanup-keep`）
    - **5 清单逐字节对照（`11,929/11,929` 文件 100% `EXACT_MATCH`）**：`collections` (`71`)、`execution` (`3,664`)、`growth` (`131`)、`host` (`219`)、`main` (`7,844`)
- **静机 3 轮交错冷 `main.json` 基准（`--partitions 4`，`ReleaseSmall`）**：
    - `wave146-stage2`：中位 `wall=8.38s`（`[7.85, 8.38, 8.38]`），中位 `cpu=21.81s`（`user ~18.83s, sys ~2.98s`；`infer 3420–3444ms, emit 3604–3614ms, write 289–301ms`）
    - `wave150-stage2`：中位 `wall=14.11s`（`[14.46, 14.11, 14.09]`，`+5.73s`），中位 `cpu=28.12s`（`user ~22.80s, sys ~5.32s`，`+6.31s`；`infer 3628–3631ms, emit 9579–10009ms, write 315–352ms`）
    - **归因备注（留待 Wave 151 `W2b` 调优波）**：退化完全集中于 `emit`（`+5.98s`、`sys +2.34s`），主因系 Arena 交错 SoA 列在 `1.5x` 增长下 `remap` 无法原地扩展而触发更多 `alloc + @memcpy + free`（相对旧 `2x` 增长）；依“先实现并提交、再单开调优波”原则留至 Wave 151 跟进。

## 4. 全量回归测试矩阵（100% PASS）

- `packages/core` (`1/1`)、`packages/dsl` (`3/3`)、`packages/pkgs` (`8/8`)、`packages/cli` (`69/69` 构建 + `99/99` / `35/35` 测试)
- **Batch A (`W2a` 核心)**：`test-arena` (`ReleaseSafe`, `1/1`)、`test-loan-lifetime-prototype` (`8/8` Zig + `6/6` TS)、`test-tagged-union`、`test-ownership-contracts`、`test-owned-collections`、`test-immutable-list`、`test-bytes-index`、`test-u64-map`（终版重验 `407/407` 步、`11,796/11,796` 测试）、`test-library-publish`（全 10 子套件）
- **Batch B (Track 2 & 3)**：`test-rx-runtime`、`test-rx-inference`、`test-library-initializers`、`test-module-artifacts`、`test-semantic-cache`（`927/927` 步、`1,047/1,047` 测试）；`test-persistent-cache` (`5/5`)、`test-nominal-origins`、`test-type-validation`、`test-type-merge`、`test-parse-cache`（`140/140` 步、`269/269` 测试）
- **Batch C (核心回归)**：`test-expression-bindings`、`test-library-link`、`test-cache-codec`、`test-rx-task-output`、`test-reduce-floating`、`test-filter-traces`、`test-map-traces`（`161/161` 测试 + 3 项 `TRACE_CHECKS=PASS`）；`test-verification`（`ReleaseSmall` 0 分区，`66/66` 步：`31` CLI 场景、`8/8` `public`、`74/74` `enum`）
- **Batch D (CLI Store/Watch TS)**：`store_paths_test.ts` (`16/16`)、`state_app_test.ts` (`8/8`)、`watch_test.ts` (`1/1`)
