# Wave 207：`RxLowerProgram` 语句/内联降级整合、`Signatures` 零拷贝折入 `Infer` 与 `cli` LRU/指纹/`loop_copy` 迁移

> 基线：`2620ea2cb` · 固定 `stage0`：**`.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap`**（`12.47 MB`，SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`）· 零新增四类越界、零 `RawCode`、`@ptrCast` `-3`、`op_switch` `+0`、`SEED_NET` `+0`、`unref=0`、`micro_wrap=0`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波核心改动

1. **`rx/analysis/program` 语意整合与 `program/statements.zig` 清退（`SH4-C`）**：
    - 在 `packages/compiler/src/rx/analysis/program/lower/` 线性穿透状态并用单一 `RxLowerProgram` 合并 `RxExecuteStatements`、`RxInlineExpression`、`RxProgramStoreBind` 与 `RxControlLayout`，物理 `git rm` [program/statements.zig](../../../packages/compiler/src/rx/analysis/program/statements.zig)（`-298L`）及 8 份旧 Facade unwrap/wrap 过渡文件；
    - 迁移 [store/initializer/](../../../packages/compiler/src/rx/analysis/store/initializer/run.rx) 摆脱 `Builder`/`inlineValue`，精简 [program.zig](../../../packages/compiler/src/rx/analysis/program.zig)（`-284L` 至 `261L`）、[store/initializer.zig](../../../packages/compiler/src/rx/analysis/store/initializer.zig)（`-29L`）与 [expression.zig](../../../packages/compiler/src/rx/analysis/expression.zig)（`-48L`，移除死 `Condition.assumeValue` 与 `Condition.Cases`）。
2. **`Signatures` 零拷贝折入 `RxExecuteInference`（`SH4-F` 收敛）**：
    - 在 `rx/analysis/inference/{assignment/validation,solve}` 与 `rx/analysis/project/{signatures,constraints/infer}` 中直接传递合并后的 `tables`、`base_index` 与 `base_counts`（消除中间 `publication/write` 拷贝）；
    - 从 `rx/analysis/project/workflow/` 移除 `Signatures` 独立调度分支并物理 `git rm` `unwrap_signatures.zx`/`wrap_signatures.zx`，瘦身 [project/constraints.zig](../../../packages/compiler/src/rx/analysis/project/constraints.zig)（`-42L` 至 `479L`）。
3. **`packages/cli` 构建 LRU、模块指纹与 `loop_copy` 收集自举（`SH5-F`）**：
    - 新增 [build/lru/](../../../packages/cli/src/cli/build/lru/record_and_prune.rx)（12 份 `.rx`/`.zx`）、[build/workspace/modules_fingerprint.zx](../../../packages/cli/src/cli/build/workspace/modules_fingerprint.zx) 与 [loop_copy/](../../../packages/cli/src/cli/loop_copy/collect.rx)（6 份 `.rx`/`.zx`），并在 [packages/cli/build/source.json](../../../packages/cli/build/source.json)、[source.zig](../../../packages/cli/build/source.zig)（`+2L`）及 [standard.zig](../../../packages/cli/build/standard.zig)（`+5L`，补充 `rmdir` 与零拷贝 `readdirMetadata`）注册导出；
    - 物理 `git rm` [build/lru.zig](../../../packages/cli/src/cli/build/lru.zig)（`-154L`），并将 [build/native.zig](../../../packages/cli/src/cli/build/native.zig)（`-36L`）与 [loop_copy.zig](../../../packages/cli/src/cli/loop_copy.zig)（`-157L`）切换至纯 RX/ZX 入口。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=10`
- **总 Zig 净删行**：`PROD_ZIG: +262 -1303 NET=-1041`（`RATIO=0.2011`、`DEL_FILES=2`：`packages/cli/src/cli/build/lru.zig`、`packages/compiler/src/rx/analysis/program/statements.zig`）
- **单文件最大 Zig 净增**：`+5 (packages/cli/build/standard.zig)`（`CAP<=50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +156 (eff +352/-196, raw +499/-391 net +108, new_files=8, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=-3(+0/-3)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0(+0/-0)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1，均在终版源码后执行通过）

1. **Track 1 试点 `w207-pilot-stage1` 增量引导构建与冷冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w204-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w207-pilot-stage1/bin/zxc-bootstrap`：**`wall=6.66s max_rss=246MB bin=12.36MB STAGE1_SMOKE=PASS`**。
2. **编译器与 CLI 构建及回归测试**：
    - `packages/compiler`：`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w207-pilot-stage1/bin/zxc-bootstrap test`（exit 0，0 failures）；
    - `packages/cli`：`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w207-pilot-stage1/bin/zxc-bootstrap`（41s，exit 0）与 `zig build test`（13s，exit 0）；
    - `packages/test`：`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w207-pilot-stage1/bin/zxc-bootstrap test-rx-inference test-rx-text test-rx-cli test-rx-store-paths test-loop-string-copy test-midend-opt test-ownership-contracts`（3m53s，exit 0；`RX CLI: 11 scenarios passed`、`test-rx-store-paths` 16/16、`RX native Store` 8/8、`RX disk project` 9/9）。
3. **规则检查**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve --verbose`（`AUDIT=PASS POW=PASS`）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
