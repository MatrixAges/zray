# Wave 202：`SH2-A` / `SH2-D` `genz` 死引擎清退、`shouldBorrowInput` 收口与 `UniquenessProgram` `Revisions`/`Work` 自举

> 基线：`f054b4cc0` · 固定 `stage0`：**`.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap`**（`12.00 MB`，SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`）· 零新增四类越界、零 `RawCode`、`@ptrCast` 净减 6 处、`op_switch` 净减 1 处、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波核心改动

1. **`genz/src/node/import_module.zig` 与 `NodeModuleCommit` 死路径退役 + `shouldBorrowInput` 单源统一**：
    - 物理 `git rm` [import_module.zig](../../../packages/genz/src/node/import_module.zig)（`-164L`），同步精简 [packages/genz/src/root.zig](../../../packages/genz/src/root.zig)（`-1L`），并从 `analysis/facade/{emit.rx, emit_model.zx, emit_tagged/request_op.zx}` 退役死操作 `NodeModuleCommit`（物理删除 `emit_tagged/{unwrap,wrap}_node_module_commit.zx` 及 [node_headers/module/](../../../packages/genz/src/analysis/node_headers/module/) 下 6 份无效模块文件）；
    - 在 [exports.zx](../../../packages/genz/src/analysis/facade/exports.zx) 新增 `borrow_eligible_input`，在 [lower.zig](../../../packages/genz/src/zx/lower.zig) 重写 `shouldBorrowInput` 复用单源判定（`+22/-69L`，净 `-47L`，消除重复 `isScalarWrapper` / `inputWordWidth`）。
2. **退役推测执行引擎 `ahead.zig`、`UniquenessMemoProbe` 与 `VisitBody`/`VisitBatch` 并流**：
    - 物理 `git rm` 零收益/高开销推测执行引擎 [ahead.zig](../../../packages/genz/src/zx/uniqueness/ahead.zig)（`-501L`），在 [uniqueness/root.zig](../../../packages/genz/src/zx/uniqueness/root.zig) 改为轻量 `Workers` + 共享 `zx.parallel.spread`；
    - 从 `analysis/facade/{dispatch_uniqueness_replay.rx, analysis_model.zx, analysis_response.zx, group.zx, analysis_tagged/request_op.zx}` 退役 `UniquenessMemoProbe` 并删除 `uniqueness_replay/{unwrap,wrap}_uniqueness_memo_probe.zx`；
    - 将 `VisitBody` 并入 `VisitBatch`，物理删除 `program/driver/{visit_body,visit_step}.rx`、`program/visit/intake/unchanged.zx`、`work/{enqueue,push}.zx` 及 `work/round/{advance,feedback,phase_feedback,publish}.rx`、`work/round/{take,prefetch,join_indices,record_growth}.zx`。
3. **吸收 `Revisions` & `Work` 调度进 `UniquenessProgram` RX/ZX 并物理删除 `work.zig`**：
    - 物理 `git rm` [work.zig](../../../packages/genz/src/zx/uniqueness/work.zig)（`-203L`）；
    - 将输入/输出 `MarkedBatch` 追踪、轮次版本修正（`Revisions` / `RevisionReset` / `RevisionWrite`、`cold_revise.zx`、`revisions_unchanged.zx`、`contains_index.zx`）与层扫描收口进 `UniquenessProgram` 纯 RX/ZX，移除 [exports.zx](../../../packages/genz/src/analysis/facade/exports.zx) 中 `uniqueness_cold_revise` / `uniqueness_revisions_unchanged` 散装入口；
    - 精简 [driver.zig](../../../packages/genz/src/zx/uniqueness/program/driver.zig)（`-111L`）、[visits.zig](../../../packages/genz/src/zx/uniqueness/program/visits.zig)（`-141L`）与 [summaries.zig](../../../packages/genz/src/zx/uniqueness/summaries.zig)（`-12L`），修复 [compiler/src/rx/analysis/inference/types.zig](../../../packages/compiler/src/rx/analysis/inference/types.zig) `const` 切片绑定使跨清单 `abi_00_<hash>` 编译通过。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=10`
- **总 Zig 净删行**：`PROD_ZIG: +276 -1407 NET=-1131`（`RATIO=0.1962`、`DEL_FILES=3`：`import_module.zig` / `ahead.zig` / `work.zig`）
- **单文件最大 Zig 净增**：`+48 (packages/genz/src/zx/uniqueness/root.zig)`（严格 `<= 50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +111 (eff +348/-237, raw +445/-1070 net -625, new_files=1, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=-6(+0/-6)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-1(+0/-1)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1，均在终版源码后执行通过）

1. **`w202-stage1` 增量引导构建与冷冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w202-stage1/bin/zxc-bootstrap`：**`wall=6.35s max_rss=243MB bin=12.46MB STAGE1_SMOKE=PASS`**（`infer 2171ms, emit 2871ms, write 294ms`，显著优于 `<= 12s / <= 1200MB / <= 13MB` 红线与 `<= 9.25s / <= 260MB` 目标；验毕清理 `w202-*` 临时产物）。
2. **源码格式、lint 与 Zig 检查**：
    - `./packages/cli/zig-out/bin/zxc fmt --write` 与 `zxc lint --max-lines 600` 覆盖所有修改/新增 `.rx`/`.zx` 文件通过；
    - `zig ast-check` 覆盖修改 `.zig` 文件，`git diff --check` 通过。
3. **编译器与端到端测试**：
    - `packages/compiler`：`zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`（exit 0）；
    - `packages/test`：`zig build test-loop-string-copy test-map-set test-midend-opt test-type-validation test-module-generation test-persistent-cache -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2`（exit 0，5/5 persistent-cache 全绿）。
4. **规则检查**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve --verbose`（`AUDIT=PASS POW=PASS`）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
