# Wave 205：`genz` 降低执行合流、Iteration/Growth 整文件吸收与 12 项 Facade 退役

> 基线：`9763b6cc5` · 固定 `stage0`：**`.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap`**（`12.47 MB`，SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`）· 零新增四类越界、零 `RawCode`、`@ptrCast` `-2`、`op_switch` `+0`、`SEED_NET` `+0`、`unref=0`、`micro_wrap=0`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波核心改动

1. **循环迭代、增长传递、`Iteration` 类型缓存与表达式状态并入 `LowerParallel` / `SharedState`**：
    - 物理 `git rm` [zx/growth.zig](../../../packages/genz/src/zx/growth.zig)（`-154L`）、[zx/iteration.zig](../../../packages/genz/src/zx/iteration.zig)（`-396L`）、[zx/iteration/execution/frame.zig](../../../packages/genz/src/zx/iteration/execution/frame.zig)（`-166L`）与 [zx/iteration_value/types.zig](../../../packages/genz/src/zx/iteration_value/types.zig)（`-55L`）；
    - 从 `analysis/facade/*` 退役 `LoopFields`、`StoreState`、`ExecuteLoopLayout`、`EntryFlags`、`LowerLoop`、`GrowthDelivery`、`IterationTypesEmit`，将非排序 `Transform`、`string_append` 与 `LowerLoop` 合流入 [tasks/parallel/execute/run.rx](../../../packages/genz/src/analysis/tasks/parallel/execute/run.rx)，`IterationTypesEmit` 合流入 [types/cache/prepare.rx](../../../packages/genz/src/analysis/types/cache/prepare.rx)（`SharedState`），并修复 `evaluate.zig` 中 `need_call` 对 `value_mode != null` `.call` 路由遗漏问题。
2. **状态构造/表示、`PublicExports`、`StableTypeNames`、`AppendReferences`、`shouldBorrowInput` 与分析扫描收口**：
    - 合并 `Construction` + `StateEntryEmit` 为 [state/conversion/emit/run.rx](../../../packages/genz/src/analysis/state/conversion/emit/run.rx)（`StateConversionEmit`），吸收 `Lower.construct` 与 `Represent.represent` 入 [zx/state_value/conversion.zig](../../../packages/genz/src/zx/state_value/conversion.zig)（修复 `Scratch` 栈/arena 生命周期）；
    - 将 `string_append_program_needs_growth` 并入 [types/definitions/growth.rx](../../../packages/genz/src/analysis/types/definitions/growth.rx)（`AbiDefinitions`）、`StableTypeNames` 并入 [names/analyze.rx](../../../packages/genz/src/analysis/names/analyze.rx)（`StableNames`）、`reference_thread` 并入 [references/discover.rx](../../../packages/genz/src/analysis/references/discover.rx)（`ReferenceGraph`）；
    - 退役 `AppendReferences`（删除 `analysis/functions/references/` 及 2 份 wrapper，`publication.zig` `.Hoisted` 直接走 `payloads.append` + `packSpan`）并删除 `Lower.hoistReferences`/`References` 与 `publication.appendAstFragment`；
    - 吸收 `Lower.shouldBorrowInput` 与 `ValueMode` 构造入 `LowerFunctionBody` RX（[functions/body/execute/](../../../packages/genz/src/analysis/functions/body/execute/run.rx)）与 [adapter_selection.zx](../../../packages/genz/src/analysis/module/workflow/execute/adapter_selection.zx)/[local_body.zx](../../../packages/genz/src/analysis/module/workflow/execute/local_body.zx)，移除 `exports.zx` 中的 `borrow_eligible_input` 与 `scalar_type`（同步删除 `types.zig:Scalar`、`node.BinaryOperator.spelling` 与 `Plain.{bind,rollback}`）；
    - 将 `PublicExports` 合入 [module/workflow/execute/entry_resume.rx](../../../packages/genz/src/analysis/module/workflow/execute/entry_resume.rx)（覆盖常规 `Phase.Auxiliary` 与 `type_only` `Phase.Types` 两条路径）与 [zx/module/execution/frame.zig](../../../packages/genz/src/zx/module/execution/frame.zig) `lowerPublic`，退役 `PublicExports` 操作与 wrapper。
3. **Zig 宿主同文件去重收口**：
    - 精简 [render.zig](../../../packages/genz/src/render.zig)（`-61L`，抽取 `BorrowedAst` 与 `chunksForSpan`）、[zx/modules.zig](../../../packages/genz/src/zx/modules.zig)（`-64L`）、[zx/names.zig](../../../packages/genz/src/zx/names.zig)（`-37L`）、[zx/references.zig](../../../packages/genz/src/zx/references.zig)（`-27L`）、[zx/expressions/evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig)（`-22L`）、[zx/render.zig](../../../packages/genz/src/zx/render.zig)（`-19L`）与 [zx/function_analysis/generated.zig](../../../packages/genz/src/zx/function_analysis/generated.zig)（`-6L`）。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=26`
- **总 Zig 净删行**：`PROD_ZIG: +585 -1629 NET=-1044`（`RATIO=0.3591`、`DEL_FILES=4`：`growth.zig`、`iteration.zig`、`iteration/execution/frame.zig`、`iteration_value/types.zig`）
- **单文件最大 Zig 净增**：`+42 (packages/genz/src/zx/state_value/conversion.zig)`（严格 `<= 50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +264 (eff +657/-393, raw +976/-917 net +59, new_files=11, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=-2(+5/-7)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0(+0/-0)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1，均在终版源码后执行通过）

1. **`w205-genz-pilot-stage1` 增量引导构建与冷冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w204-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w205-genz-pilot-stage1/bin/zxc-bootstrap`：**`wall=5.61s max_rss=240MB bin=12.18MB STAGE1_SMOKE=PASS`**（`infer 2009ms, emit 2793ms, write 263ms`；首次冷启动含页映射 `7.68s / 238MB / 12.18MB`；体积与 RSS 均优于 `w204-stage2` `12.47MB / 242MB`）。
2. **源码格式、lint 与 Zig 检查**：
    - `./packages/cli/zig-out/bin/zxc fmt --write` 与 `zxc lint --max-lines 400` 覆盖 82 份改动 `.rx`/`.zx` 文件全过；
    - `zig ast-check` 覆盖 22 份改动 `.zig` 文件全过，`git diff --check` 通过。
3. **编译器与端到端测试**：
    - `packages/compiler`：`zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w205-genz-pilot-stage1/bin/zxc-bootstrap`（exit 0，含 `zx-integration-tests` 检验 `genz_exports`）；
    - `packages/test`：`zig build test-loop-string-copy test-map-set test-midend-opt test-ownership-contracts test-module-generation -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w205-genz-pilot-stage1/bin/zxc-bootstrap`（exit 0）。
4. **规则检查**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve --verbose`（`AUDIT=PASS POW=PASS`）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
