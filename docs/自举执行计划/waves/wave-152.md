# Wave 152 收口记录（`emit` 性能根治 + `rx`/`zx` 正向自举 + Tier 2 里程碑不动点与引导器刷新）

- **日期**：2026-12-04
- **基线**：`master@cbe305089`
- **验收等级**：**Tier 2 里程碑全验波**（清缓存 3 阶段自编译 `wave152-stage2 == wave152-stage3` 精确不动点 + 5 清单逐字节一致 + 3 轮交错冷 `main.json` 基准 + `packages/{core,dsl,pkgs,compiler,cli}` 与全量 `packages/test` Batches A–D + 刷新固定引导器 `wave152-stage2`）

## 1. 核心交付

1. **Track 1 — `genz` `emit` 性能根治与零分配契约保全（`packages/genz/src/analysis/`）**：
    - 彻底根治 Wave 150/151 暴露的 `emit` $O(N^2)$ 退化（`emit` 中位从 `11.84s` 降至 **`4.19s`**，提速 **2.82x / `-7.65s`**；冷 `main.json` 墙钟从 `16.36s` 降至 **`8.81s`**，仅较固定基线 `wave146-stage2` `7.92s` `+0.89s`，处于 1s 容差内）：
        - 在 `analysis/state/` 解耦 `element_storage[List(Obj)]` 与 `selected[Obj]`，新增 `state/{grown,grown_table,has_list,native_tuples,pure_built}.zx` 与 `types/shared/inline_list.zx`；
        - 消除 `.d.zx`（`native_modules`）深层子对象装箱，修复 `duplicates.zx` 在含列表可变对象上的误装箱；
        - 消除 `access/projection/raw.zx` 只读成员列表的 `fromSlice(...).view()` 重建，并修正 `growth/declarations/slice_methods.zx` 与 `iteration/layout/deep_candidate.zx`；
        - 在 `state/frozen.zx` 中保留 `pure_built`（非增长函数内构造对象）及全可选分发信封（`all_optional`，如 6 个门面 `dispatch_*.rx` 响应体）的内联值布局，确保 `compiler.validateIr` 在 `FailingAllocator(0)` 下 100% 零堆分配（`test-type-validation` 105/105 全绿）。
2. **Track 2 — `packages/compiler/src/rx/` 监视表与流程自举（`DEL_FILES=3`）**：
    - 物理删除 3 个 `.zig` 文件：`packages/compiler/src/rx/analysis/inference/watchlist.zig`（`-60L`）、`packages/compiler/src/rx/analysis/inference/watchlist/wake.zig`（`-48L`）与 `packages/compiler/src/rx/analysis/project/constraints/watchlist_run.zig`（`-96L`）（同步清理旧 `watchlist/plan.zx`）；
    - 将约束监视表升级并端到端吸收为 $O(1)$ 事件驱动纯 ZX 分桶实现（`inference/watchlist/{model,seed,next}.zx` + `solve/{model,start,step_watchlist}`，配合 `constraints.zig` `cloneWatchItem` 持久化进 `workspace`）；
    - 将枚举成员限定名组装吸收进 `enum_member.zx`，精简 `prepare.zig`（`-79L`）、`flow_compile.zig`（`-58L`）、`flow.zig`、`contracts.zig`、`source_graph.zig` 与 `inference/{types,expression,objects,sequences,nodes}.zig`；
    - 修复 `rx/analysis/project.zig:47` Zig 结构体字面量从左到右求值在 `state.run()` 分配前先拷贝空 `arena` 的内存泄漏与 OOM 缺陷（`test-library-initializers` 与 `test-rx-inference` 零泄漏全绿）。
3. **Track 3 — `packages/compiler/src/zx/` 与 `backends/zig/` 自举与 `TypeHashIndex` 持久化修复（`DEL_FILES=2`）**：
    - 物理删除 2 个 `.zig` 文件：`packages/compiler/src/zx/analysis/types/index_refresh.zig` 与 `packages/compiler/src/zx/modules/project/target/registry.zig`，将类型索引刷新与包目标选择吸收至纯 RX/ZX（`ready.zx`、`admit.zx`）；
    - 将 `unit_meta` 融合至 `function_files/register.rx`，将 `manifestDigest` 迁入 `library_publication/manifest_digest.zx`，精简 `backends/zig/{output,modules,library,cache}.zig`（`output.zig -84L`）与 `zx/{parse,parse_cache,types,commit,ownership/check}.zig`；
    - 修复 `zx/modules/link/source/workflow/host.zig`、`analyzer/host/root.zig`、`source_signature.zig` 与 `resolving/host.rx` 中 `TypeHashIndex` `index_update` 持久化漏接，消除跨 4,960 模块的 $O(N^2)$ 重建（`infer` 从 `9.51s` 降至 `3.74s`）。
4. **工程约束更新**：
    - 按用户最新指令将单波硬上限由 `90 分钟 / 3 次压缩` 放宽至 **`180 分钟 / 6 次压缩`**，同步登记至 `docs/user_request.jsonl`、`AGENTS.md`、任务清单与自动化脚本。

## 2. 门禁与量化审计

- `git diff --check`：**PASS**
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**
- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`：**`AUDIT=PASS POW=PASS`**
    - **总 Zig 净删行**：`-1,155`（`+630 / -1,785`，`RATIO=0.3529`，`FILES_ZIG=40`）
    - **整文件物理删除（`DEL_FILES`）**：`5`（`rx/analysis/inference/watchlist.zig`、`rx/analysis/inference/watchlist/wake.zig`、`rx/analysis/project/constraints/watchlist_run.zig`、`zx/analysis/types/index_refresh.zig`、`zx/modules/project/target/registry.zig`）
    - **单文件最大 Zig 净增**：`+26`（`packages/compiler/src/rx/analysis/project/constraints.zig`，`CAP <= 50`）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX**：`+1,023`（`eff +1,398 / -375`，`raw +1,925 / -616` net `+1,309`，`new_files=11`，`unref=0`，`micro_wrap=0`）
    - **治理指标**：`ptrCast=-2 (+8/-10)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-1 (+0/-1)`、`entries=+0`、`prot_empty=True`、`serve_procs=0`

## 3. Tier 2 里程碑验收实测（`export ZXC_RESIDENT_GENERATOR=0`）

- **格式与静态检查**：全部变更/新建 `.rx`/`.zx` 通过 `zxc fmt --check` & `zxc lint`（`FMT_LINT=PASS`）；全部修改 `.zig` 通过 `zig ast-check`。
- **清缓存三阶段自编译不动点（`ReleaseSmall -Dgenerated-partitions=4`）**：
    - `wave152-stage1` 冒烟（`smoke_stage1.py --timeout 30`）：**`STAGE1_SMOKE=PASS`**（`15.6s`）。
    - `wave152-stage2 == wave152-stage3` 二进制 SHA-256 **逐字节精确一致**：
      `0b2afab23d0da524d44af388e380414ca55c85b0259a33d37d860fa3672ef3da`
    - 5 清单生成 Zig 产物 `diff -rq`（`collections`、`execution`、`growth`、`host`、`main`）：**5/5 `EXACT_MATCH`**。
    - 固定引导器已刷新并登记于 `.zig-cache/.cleanup-keep`（`.zig-cache/verification-tmp/wave152-stage2/bin/zxc-bootstrap`），移除已退役的 `wave150-stage2` 与临时缓存目录。
- **3 轮交错冷 `main.json` 基准（`--partitions 4`，`ReleaseSmall`，均使用各阶段自编译 `stage2` 工具链）**：
    - 固定基线 `wave146-stage2` 中位：`infer 3,481ms, emit 3,629ms, write 280ms | real 7.92s, user 18.92s, sys 2.91s`
    - 本波 `wave152-stage2` 中位：`infer 3,736ms, emit 4,193ms, write 340ms | real 8.81s, user 23.45s, sys 3.31s`
    - 对比：较 `wave150-stage2`（`emit 11.84s / real 16.36s`）`emit` 提速 **2.82x（`-7.65s`）**、墙钟下降 **`-7.55s`**；较固定基线 `wave146-stage2` 墙钟 **`+0.89s`**（处于 1s 单阶段容差与 `<3s` 累计红线内）。
- **全量包与回归矩阵（`-Dstage0=.../wave152-stage2/bin/zxc-bootstrap -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - 包级构建与单测：`packages/core` `zig build`、`packages/dsl` `zig build`、`packages/pkgs` `zig build`、`packages/compiler` `zig build test`（`COMPILER_TEST=PASS`）、`packages/cli` `zig build test` & `zig build`（`CLI_BUILD_TEST=PASS`）全部通过。
    - `packages/test` Batch A：`test-arena`、`test-tagged-union`、`test-ownership-contracts`、`test-owned-collections`、`test-immutable-list`、`test-bytes-index`、`test-u64-map`、`test-library-publish` — **100% PASS**。
    - `packages/test` Batch B：`test-rx-runtime`、`test-module-artifacts`、`test-semantic-cache`、`test-persistent-cache`、`test-nominal-origins`、`test-type-merge`、`test-parse-cache`、`test-type-validation`（**105/105 PASS，零分配**）、`test-library-initializers`（**PASS，零泄漏**）、`test-rx-inference`（**PASS，零泄漏**） — **100% PASS**。
    - `packages/test` Batch C：`test-expression-bindings`、`test-library-link`、`test-cache-codec`、`test-rx-task-output`（32/32）、`test-reduce-floating`、`test-filter-traces`、`test-map-traces`、`test-verification`（74/74） — **100% PASS**。
    - `packages/test` Batch D：`test-rx-store-paths`（16/16）、`test-rx-state-app`（8/8）、`test-watch-recovery`（1/1） — **100% PASS**。
