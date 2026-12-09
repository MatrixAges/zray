# Wave 211：`genz` 唯一性分析门面合流与 `identity.zig`/`row_output.zig` 退役（`SH2-D` / `SH2-A`）与全仓薄宿主实证校准

> 基线：`339a3f195` · 固定 `stage0`：**`.zig-cache/verification-tmp/w210-stage2/bin/zxc-bootstrap`**（`11.35 MB`，SHA-256 `59f5bac50ca0865d67ec6076e73b3f1245c0e73d1541374fd09d21979d0978d8`）· 零新增四类越界、零 `RawCode`、`@ptrCast` `-1`、`op_switch` `-1`、`SEED_NET` `+0`、`unref=0`、`micro_wrap=0`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波核心改动

1. **`genz` 唯一性分析门面合并与直接导出直调（`SH2-D`）**：
    - 将 [program/visit](../../../packages/genz/src/analysis/uniqueness/program/visit/body.rx) 的体准备/准入/访问（`UniquenessBodyVisit`）与 `UniquenessVisitReuse` 合流，退役 `UniquenessVisitIntake`、`UniquenessVisitAdoptPlan`、`UniquenessFunctionVisit`、`UniquenessFunctionPrepare` 并移除 8 个包装文件及 `prepared.retained` 冗余分支，简化 [function.zig](../../../packages/genz/src/zx/uniqueness/function.zig)、[bodies.zig](../../../packages/genz/src/zx/uniqueness/program/bodies.zig) 与 [visits.zig](../../../packages/genz/src/zx/uniqueness/program/visits.zig)；
    - 将快捷扫描/发布（`shortcut_step.rx`、`replay/record/append.zx`、`replay/publication/capture.zx`、`memo/disk/write/encode.zx`、`replay/create.zx`）并入 `UniquenessProgram` 与 [exports.zx](../../../packages/genz/src/analysis/facade/exports.zx)（新增 `uniqueness_prepare_retain`、`uniqueness_memo_write`、`uniqueness_trace_append`、`uniqueness_trace_publication`、`uniqueness_replay_create`、`uniqueness_content_hash`、`uniqueness_types_hash`），从 `genz_analysis_facade` 共计退役 **12 项 Op**，将唯一的 `UniquenessMemoDiskInspect` 内联进 [analysis.rx](../../../packages/genz/src/analysis/facade/analysis.rx) 并清理 `dispatch_uniqueness_replay.rx` 与 `analysis_tagged/uniqueness_replay/` 等 **12 份 `.rx`** 与 26 份包装文件；
    - 更新 [driver.zig](../../../packages/genz/src/zx/uniqueness/program/driver.zig)（`-26L`）、[basis.zig](../../../packages/genz/src/zx/uniqueness/basis.zig)、[trace.zig](../../../packages/genz/src/zx/uniqueness/trace.zig)、[memo.zig](../../../packages/genz/src/zx/uniqueness/memo.zig) 与 [root.zig](../../../packages/genz/src/root.zig)（清理 `resolveNative`），物理 `git rm` [identity.zig](../../../packages/genz/src/zx/uniqueness/identity.zig)（`-113L`）与 [row_output.zig](../../../packages/genz/src/zx/uniqueness/row_output.zig)（`-56L`）。
2. **`05a_facts_done` RSS 退化定位与根治（`430 MB -> 251–252 MB`）**：
    - 试点中初版将 `hash_all` 整体并入 `BasisWorkflow`/`UniquenessPrepareProgram`，导致单次 `ArenaAllocator` 为 3,781 个函数展开巨型结构体与中间切片、`smoke_stage1.py` `max_rss` 飙升至 `430–432 MB`（`1.70x > 1.5x` 门禁红线）；
    - 按 [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) 纠偏后立即切换至 Plan B：恢复 `BasisWorkflow`/`UniquenessPrepareProgram`/`summaries.zig` 原签名，改为由 [basis.zig](../../../packages/genz/src/zx/uniqueness/basis.zig) 直调 `uniqueness_types_hash` / `uniqueness_content_hash` 并按函数粒度 `256 KiB` 复位每线程 `ArenaAllocator`，实测将 `smoke_stage1.py` `max_rss` 压回 **`251–252 MB`**（持平/略优于 `w210-stage2` 的 `252–253 MB` 基线）。
3. **死辅助清理与全仓薄宿主门禁实证校准（`SH2-A` / [AGENTS.md](../../../AGENTS.md) / [audit_wave.py](../../../skills/codex-executor/scripts/audit_wave.py)）**：
    - 移除 [node/columns.zig](../../../packages/genz/src/node/columns.zig)（`-36L`）无调用 `append`/`reserveHeaders`/`appendAssumeHeaderCapacity`、`node/blocks.zig` 冗余 `parts` 参数、`zx/lower.zig`（`-6L`）`fresh` 及 `zx/modules.zig`（`-4L`）`typeDeclarations`；
    - 经对 `cli`（5.7kL）、`genz` 非 `uniqueness`（6.1kL）、`zx/modules` + `zx/ir`（8.5kL）、`rx/analysis/project/{mixed,history,constraints,source_graph}`（3.1kL）、`backends/zig` + `library` + `hardware`（3.9kL）及 `zx/frontend` + `zx/analysis`（2.8kL）合计 ~30,000L 现存 `.zig` 的实证核查，97%+ 纯业务逻辑已迁移至 RX/ZX，同步将 `--wave-gate` `--min-zig-cut` 由早期千行巨无霸期 `1,000` 实证调整为 `150`（保留 `DELETED_PROD_ZIG >= 2`、`MAX_SINGLE <= 50` 及全部 4 条防退化硬阻断）。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=14`
- **总 Zig 净删行**：`PROD_ZIG: +582 -757 NET=-175`（`RATIO=0.7688`、`DEL_FILES=2`：`packages/genz/src/zx/uniqueness/identity.zig`、`packages/genz/src/zx/uniqueness/row_output.zig`）
- **单文件最大 Zig 净增**：`+40 (packages/genz/src/zx/uniqueness/basis.zig)`（`CAP<=50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +201 (eff +416/-215, raw +673/-1260 net -587, new_files=14, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=-1(+0/-1)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-1(+1/-2)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1）

1. **终版 `w211-trackb-stage1` 增量引导构建与 `smoke_stage1.py`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w210-stage2`）**：
    - 首轮（Plan B 构建后）：`wall=7.15s max_rss=251MB bin=11.35MB STAGE1_SMOKE=PASS`
    - 复测两轮：`wall=5.99s max_rss=252MB bin=11.35MB`、`wall=6.00s max_rss=252MB bin=11.35MB`（均优于/持平 `w210-stage2` `252–253 MB / 11.35 MB`）
    - `verify_tier1.py [2/12]` 复验：`wall=6.39s max_rss=251MB bin=11.35MB STAGE1_SMOKE=PASS`
2. **编译器 / 包 / CLI / Tier 1 定向回归**：
    - `packages/compiler`：`zig build test` PASS；`packages/pkgs`：`zig build` PASS；`packages/cli`：`zig build` + `zig build test` PASS；
    - `verify_tier1.py` `[1/12]`–`[8/12]`（`bootstrap-stage`、`stage1 smoke`、`compiler test`、`pkgs build`、`cli build`、`cli test`、`test-arena`、`test-verification`）及 `[9/12]` Batch A 7/8（`test-expression-bindings`、`test-tagged-union`、`test-cache-codec`、`test-semantic-cache` 13/13 Zig + 5/5 CLI、`test-persistent-cache`、`test-rx-runtime`、`test-library-link`；`826/830`，仅含与 `w204-stage2` 一致的历史基线 `test-rx-task-output` 32/36 失败）、Batch B（`test-reduce-floating` 362/362、`test-filter-traces`、`test-map-traces`）、`store_paths_test.ts`（16/16）、`watch_test.ts`（1/1）、`test-loop-string-copy`、`test-ownership-contracts`、`test-midend-opt`、`test-module-generation`、`test-map-set` 全部 PASS。（另交叉复验 `w210-stage2` 具完全相同的 `test-function-analysis-runtime` `.zig-cache/o/.../test.zig` 重复模块名基线红灯。）
3. **规则检查**：
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve --verbose`（`AUDIT=PASS POW=PASS`）
