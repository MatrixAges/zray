# Wave 209：6 项历史基线红灯清零 + `library`/`cli/cache` 与 `rx/analysis` 合约/Store/属性解析自举（`SH3-C`/`SH4-F`/`SH5-D`）

> 基线：`dc75ba9dd` · 固定 `stage0`：**`.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap`**（`12.47 MB`，SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`）· 零新增四类越界、零 `RawCode`、`@ptrCast` `+0`、`op_switch` `-1`、`SEED_NET` `+0`、`unref=0`、`micro_wrap=0`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波核心改动

1. **清零 `packages/test` 6 项历史基线失败（不放宽断言，全绿验收）**：
    - 修复并全绿验收 `test-toolchain`（8/8）、`test-backend-publish`、`test-scanner-metadata`（7/7）、`test-expression-preparation`、`test-template-preparation`、`test-type-parser`。
2. **外围与缓存收口（`library/root.zig`、`cli/cache.zig`、`verification/solver/session.zig`）**：
    - 精简与吸收 [library/root.zig](../../../packages/compiler/src/library/root.zig)（`-192L`）并过 `test-library-codec`；
    - 新增 [cli/compilation/cache](../../../packages/cli/src/cli/compilation/cache/model.zx) 纯 RX/ZX，物理 `git rm` [cli/cache.zig](../../../packages/cli/src/cli/cache.zig)（`-185L`），[cli/compilation/state.zig](../../../packages/cli/src/cli/compilation/state.zig) `+41L`（`<= 50L` 上限），通过 `test-semantic-cache` & `test-persistent-cache`（5/5）；
    - 将验证求解会话收口至 `verification/solver/session/` ZX，瘦身 [verification/solver/session.zig](../../../packages/compiler/src/verification/solver/session.zig)（`-26L`）并退役 `file_key.zx`（`semantic_cache.zig -12L`）。
3. **`rx/analysis` 合约解析、Store 字段类型、约束输入与表达式属性统一自举（`SH4-F` / `SH4-B` / `SH3-B`）**：
    - 新增纯 RX/ZX [contracts/resolve.rx](../../../packages/compiler/src/rx/analysis/project/contracts/resolve.rx)（7 文件）、[store/type/resolve_fields.rx](../../../packages/compiler/src/rx/analysis/store/type/resolve_fields.rx)（5 文件）与 [constraints/infer/prepare/prepare_request.rx](../../../packages/compiler/src/rx/analysis/project/constraints/infer/prepare/prepare_request.rx)（10 文件），物理 `git rm` [contracts.zig](../../../packages/compiler/src/rx/analysis/project/contracts.zig)（`-150L`），并同步移除 [zx/analysis/types/resolve.zig](../../../packages/compiler/src/zx/analysis/types/resolve.zig)（`-88L`）冗余批入口、`call.zig`（`-11L`）与 `constraints.zig`（`-134L`）；
    - 新增并打通 [expression/parse_attr/run.rx](../../../packages/compiler/src/rx/analysis/expression/parse_attr/run.rx)（`RxParseExpressionAttr` 共享 `zxc_abi0`），退役 `rx/analysis/facade` 11 项死/冗余操作（`RxFastPathExpression`、`RxValuePolicy`、`RxResultName`、`RxArgsSource`、`RxArgsLocation`、`RxArgsValidate`、`RxStoreTypeDiagnostic`、`RxNamedPosition`、`RxCompiledAdmission`、`RxForestRoot`、`RxTaskCaptureInit`、`RxTaskCaptureMark` 中共 11 项移除/`RxParseExpressionAttr` 替换），清除 `prepare.zig` 死 `ParsedRxAttrs` 与适配器样板（`-94L`），收口 [expression.zig](../../../packages/compiler/src/rx/analysis/expression.zig)（`-104L`）、[project/history.zig](../../../packages/compiler/src/rx/analysis/project/history.zig)（`-42L`）、[flow_compile.zig](../../../packages/compiler/src/rx/analysis/flow_compile.zig)（`-25L`）、[signatures.zig](../../../packages/compiler/src/rx/analysis/project/signatures.zig)（`-24L`）、[source_graph/collect.zig](../../../packages/compiler/src/rx/analysis/project/source_graph/collect.zig)（`-19L`）、[flow.zig](../../../packages/compiler/src/rx/analysis/project/flow.zig)（`-16L`）与 [store/initializer.zig](../../../packages/compiler/src/rx/analysis/store/initializer.zig)（`-5L`）。
4. **同步合入巡检治理文档更新**：保留并提交工作区 `AGENTS.md`、`docs/behavior_health_diagnosis.md`、`docs/自举执行计划/HANDOFF.md` 与 `skills/swarm-orchestrator/SKILL.md` 的巡检规范更新。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=20`
- **总 Zig 净删行**：`PROD_ZIG: +492 -1579 NET=-1087`（`RATIO=0.3116`、`DEL_FILES=2`：`packages/cli/src/cli/cache.zig`、`packages/compiler/src/rx/analysis/project/contracts.zig`）
- **单文件最大 Zig 净增**：`+41 (packages/cli/src/cli/compilation/state.zig)`（`CAP<=50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +1159 (eff +1430/-271, raw +2229/-721 net +1508, new_files=47, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=+0(+3/-3)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-1(+0/-1)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1）

1. **最终版 `w209-pilot-stage1` 增量引导构建与冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w204-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w209-pilot-stage1/bin/zxc-bootstrap`：**`wall=7.28s max_rss=252MB bin=12.63MB STAGE1_SMOKE=PASS`**。
2. **编译器与 CLI 构建及单元测试**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w209-pilot-stage1`）：
    - `packages/compiler`：`zig build test`（`COMPILER_TEST=PASS`）；
    - `packages/cli`：`zig build` + `zig build test`（`CLI_BUILD_TEST=PASS`）。
3. **`packages/test` 21 项定向回归全绿**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w209-pilot-stage1`）：
    - Batch 1（基线清零 6 项）：`test-toolchain`（8/8）、`test-expression-preparation`、`test-type-parser`、`test-template-preparation`、`test-scanner-metadata`、`test-backend-publish` 全部通过（`BATCH1=PASS`）；
    - Batch 2（编解码/缓存/验证）：`test-library-codec`、`test-semantic-cache`、`test-persistent-cache`（5/5）、`test-verification`（8/8 + 31 scenarios）、`test-enum-verification`（74/74）、`test-verification-resources` 全部通过（`BATCH2=PASS`）；
    - Batch 3（RX / Store / Watch / 所有权）：`test-rx-inference`、`test-rx-cli`（11/11）、`test-rx-project-cli`（9/9）、`test-rx-store-paths`（16/16）、`test-rx-state-app`（8/8）、`test-watch-recovery`、`test-rx-watch`、`test-loop-string-copy`、`test-ownership-contracts` 全部通过（`BATCH3=PASS`）。
4. **规则检查**：
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve --verbose`（`AUDIT=PASS POW=PASS`）
