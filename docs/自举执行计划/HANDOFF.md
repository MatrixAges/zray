# 自举执行交接文档（HANDOFF）

> 单文件覆写，不堆叠流水账。每次 `/goal` 会话收口时覆写为最新基线与下一波执行计划。

## 1. 当前最新基线（Wave 147 收口）

- **最新主干基线**：`master`（本波全量提交并推送，工作区干净、零后台残余进程）
- **固定 Tier 2 引导器（`stage0`）**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（SHA-256: `7c2ef6b16bc1858bfe7320eb9e1eba162f6cbd688a98bbaa66c5a8851d65874b`，已登记于 `.zig-cache/.cleanup-keep`；本波增量编出的 `stage1` 于 `packages/compiler/zig-out/bin/zxc-bootstrap` 验证了 `packages/cli` 与全部目标测试）
- **历史可比基准**：`wave144-stage2` 冷 `main` 中位 `wall=6.768s / cpu=21.076s` → `wave146-stage2` 冷 `main` 中位 `wall=7.706s / cpu=21.407s`（Wave 147 为 Tier 1 快验波，仅验证增量 `stage1` 与功能/回归测试，未重复 3 轮冷基准；距上次 Tier 2 为 1 波，下次 Tier 2 里程碑波为 Wave 151 或触及 Store/ABI/分配器大改时）
- **任务清单状态**：
    - [docs/todos_diagnosis.md](docs/todos_diagnosis.md)：`Stage 0` `[x]`；`Stage 1` 除延后的 `S1-A3` `ExternalFunctionTable` 跨包侧表与 `S1-B1` `StringInterner` 按需接入外已全部 `[x]`；已进入 `Stage 2`（`W2a` `ZxSlice(T)` 待启）。
    - [docs/todos_self_hosted.md](docs/todos_self_hosted.md)：累计先行物理删除 40 个以上生产 `.zig`（本波净删 `-1,197L` / `DEL_FILES=9`）。

## 2. 本波（Wave 147）已完成交付

- **Track 1（全部 3 项历史基线回归清零）**：
    - 修复 [packages/compiler/src/zx/modules/project/target/package/admit.zx](packages/compiler/src/zx/modules/project/target/package/admit.zx)：将 `if (in.duplicate)` 判定提前至 `if (!in.present)` 之后、`classify` 之前，解决 duplicate specifier 分支传空 `entry` 误报 `InvalidSource` 的问题（`rejection_test` 全过）。
    - 修复 [packages/cli/src/cli/rx/collection.zig](packages/cli/src/cli/rx/collection.zig#L324)：于 `collectReferenceEvents` 与 `parseCollectionXml` 中将 `file.relative` 拷贝至长生命周期 `self.allocator`（`result.arena`），彻底消除 `store_arena.deinit()` 提前释放导致的 `.path` 悬垂/内存重叠缺陷（`store_paths_test.ts` 16/16 全绿）。
    - 更新 [packages/test/tests/library/imports/identity_test.zig](packages/test/tests/library/imports/identity_test.zig#L32)：适配 `genz` 对单调用 `{ return in }` 的跨模块内联语义，校验 `bundle.entry.source.len > 0`、`pub fn` 存在与 `bundle.types.len > 0`（`test-library-link` 全过）。
- **Track 2（`rx/analysis/project/mixed` 与 `rx/analysis/store` 纯 RX/ZX 自举，净删 `-715L`）**：
    - 物理删除 `packages/compiler/src/rx/analysis/project/mixed/{cutoff,imports,relocate}.zig`（3 个 `.zig` / `-306L`）：吸收裁剪评估进 `history/record.rx`、整窗重定位循环进 `relocate/window.zx`、导入行批次收集与校验进 RX `<Loop>` `imports/{collect_batch,step}.rx` 与 `imports/{open_batch,step_input,advance_batch}.zx`。
    - 将逐对象 Store 初始值字段收集上收至 `store/prepare/{run.rx,compile.rx,compile_object.zx,open_objects.zx,model.zx}`（`RxPrepareStoreDefinition`），并清理 `store/{initializer,registry,references}.zig` 与 `mixed/{rx,reuse,state,zx}.zig` 冗余包装与死代码。
- **Track 3（`packages/genz/src/` 自举减法，净删 `-482L`）**：
    - 物理删除 6 个 `.zig`：`zx/uniqueness/flow/execution.zig`（`-202L`，分层 DAG 与不动点工作列表全迁入 RX `<Loop>` `analysis/uniqueness/flow/solve/`）、`zx/collections/workflow.zig`（`-81L`，并入 `LowerParallel` 与 `collections/workflow/dispatch.zx`）、`zx/state_value/{ownership,list}.zig`（`-114L`，并入 `state/conversion/emit/execute.rx`）、`zx/uniqueness/program/cold.zig`（`-50L`，迁入 `cold_revise.zx`/`revisions_unchanged.zx`/`slots/path.zx`）、`zx/tagged_union.zig`（`-48L`，迁入 `analysis/expressions/tagged_union/*` 7 模块）。
    - 同步精简 `summaries.zig`（`-46L`）、`slots.zig`（`-37L`）、`aggregate.zig`、`conversion.zig`、`work.zig`，严守零改动 `analysis/uniqueness/atomic/` 与无 `zig:*`/`mutable_opaque`。

## 3. 本波（Wave 147）验收实测

- **工作量与架构门禁（`audit_wave.py --base HEAD --wave-gate --check-serve`）**：**`AUDIT=PASS POW=PASS`**
    - `PROD_ZIG`: `+695 -1892 NET=-1197 DEL_FILES=9`
    - `MAX_SINGLE`: `+40`（`genz/src/zx/uniqueness/flow.zig` 与 `program/driver.zig`，`<= +50`）| `SEED_NET`: `+0`
    - `EFF_RX_ZX`: `+749`（18 新建 `.rx`/`.zx`，1 删除 `analysis/collections/workflow/run.rx`，`unref=0`，`micro_wrap=0`）
    - `GOV`: `ptrCast=-6`, `bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=+0`, `prot_empty=True`, `diff_check=ok`, `serve_procs=0`
- **静态检查**：全部修改 `.zig` 过 `zig ast-check`；53/53 新增或修改 `.rx`/`.zx` 逐一通过 `zxc fmt --check` 与 `zxc lint`。
- **增量自举与回归测试（`stage1` 基于 `wave146-stage2`，`-Dgenerated-partitions=4`，`ZXC_RESIDENT_GENERATOR=0`）**：
    - `packages/compiler` `bootstrap-stage`（`ReleaseSmall`，13 entries / 4,856 modules）与 `packages/cli` 构建（`ReleaseSmall`）：**PASS**
    - `packages/compiler` `zig build test -Doptimize=ReleaseSafe` 与 `packages/cli` `zig build test -Doptimize=ReleaseSmall`：**全部 PASS**
    - `node packages/test/tests/rx/cli/store_paths_test.ts packages/cli/zig-out/bin/zxc`：**16/16 PASS**
    - `packages/test` `ReleaseSmall`：`test-library-link`、`test-rx-inference`、`test-rx-runtime`、`test-rx-store-runtime`、`test-rx-store-loop`、`test-stores`、`test-ownership-contracts`、`test-rx-text`、`test-xml-expression`、`test-rx-cli`（11 scenarios）、`test-rx-store-paths`（16/16）、`test-rx-project-cli`（9/9）、`test-semantic-cache`、`test-module-generation`：**全部 PASS**
    - `packages/test` `ReleaseSafe`：`test-expression-bindings`：**PASS**

## 4. 已知平台约束（无遗留失败）

- 全部已知历史基线测试失败（`store_paths_test.ts`、`rejection_test`、`identity_test`）已在本波清零。
- **Zig `0.17.1` macOS aarch64 编译器限制（不变）**：`-Odebug` 下 `parser.zig:421` 对 `zxc_partition_*.o` 启用 `-fno-llvm` 会触发 `scratch.allocator().ptr` 跨边界问题（`test-expression-bindings` 须用 `-Doptimize=ReleaseSafe`）；`zig test -Osafe` 编译 `test-xml-expression`/`test-library-link` 触发 Zig 0.17.1 编译器自身 SEGV（须用 `-Doptimize=ReleaseSmall`）。

## 5. 下一波（Wave 148）建议执行计划

- **模式**：`CODEX_DELEGATION=off`，继续使用原生 Antigravity `swarm`（3 个 `Gemini 4 Neon (Medium)` worker，`workspace="share"`，单波硬上限 **90 分钟或 3 次压缩**）。
- **验证档位**：**Tier 1 快验**（固定 `stage0` 仍为 `.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`，距上次 Tier 2 为 2 波；若选 `W2a` ABI 改造则切换为 Tier 2 并刷引导器）。
- **推荐三轨选区（纯算法大步自举，完全互斥 `--owns` 与互斥 `.rx` facade）**：
    - **Track 1（`packages/genz/src/zx/` 剩余 `SH2-B`/`SH2-C`/`SH2-E`/`SH2-F`）**：继续吸收 `zx/state_value/{root,conversion}.zig`、`zx/iteration_value/*`、`zx/value_call/*`、`zx/transform/execution.zig`、`zx/expressions/evaluate.zig`、`zx/functions/body.zig`、`zx/invocation/execute.zig` 与 `zx/construction/publication.zig` 中可静态化/RX化的降级编排，物理删除 ≥3–5 个 `.zig`。
    - **Track 2（`packages/compiler/src/rx/analysis/` `SH4-B`/`SH4-C`/`SH4-F`/`SH4-G`）**：吸收 `rx/analysis/project/mixed/{ahead,reuse,rx,zx,state}.zig`、`store/{initializer,registry,references}.zig` 或 `flow_compile/traversal.zig` + `project/constraints/{watchlist_run,watchlist_target}.zig` / `inference/watchlist*` 逻辑，物理删除 ≥3 个 `.zig`。
    - **Track 3（`packages/compiler/src/zx/{modules,analysis,ir}/` `SH3-B` / `SH3-D` / `SH3-E` 或 `SH0-A` 前置）**：推进 `zx/modules/semantic_cache/`（`entries.zig`、`native.zig`、`compiled_context.zig`）或 `zx/analysis/` / `zx/ir/`（与 `Track 1/2` 零冲突），确保单波合计 `PROD_ZIG_NET <= -1,000`、`DELETED_PROD_ZIG >= 2`、`AUDIT=PASS POW=PASS`。
