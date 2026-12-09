# Wave 206：`rx/analysis/inference` 100% 清零与 `project/constraints` 端到端自举合流

> 基线：`0860cc9c7` · 固定 `stage0`：**`.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap`**（`12.47 MB`，SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`）· 零新增四类越界、零 `RawCode`、`@ptrCast` `-38`、`op_switch` `-2`、`SEED_NET` `+0`、`unref=0`、`micro_wrap=0`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波核心改动

1. **`rx/analysis/inference/` 业务 `.zig` 100% 清零（`SH4-D` 完结）**：
    - 物理 `git rm` [inference/types.zig](../../../packages/compiler/src/rx/analysis/inference/types.zig)（`-741L`）、[inference/expression.zig](../../../packages/compiler/src/rx/analysis/inference/expression.zig)（`-277L`）、[inference/nodes.zig](../../../packages/compiler/src/rx/analysis/inference/nodes.zig)（`-164L`）、[inference/scope.zig](../../../packages/compiler/src/rx/analysis/inference/scope.zig)（`-134L`）、[inference/objects.zig](../../../packages/compiler/src/rx/analysis/inference/objects.zig)（`-109L`）与 [inference/sequences.zig](../../../packages/compiler/src/rx/analysis/inference/sequences.zig)（`-73L`），使 `rx/analysis/inference/` 目录下剩余 `.zig` 文件数降为 `0`；
    - 在 `inference/expr/`（`comp/`, `leaf/`, `scope/`, `stack/`, `operators/`）与 `inference/graph/` 纯 RX/ZX 中完成表达式栈式遍历（`EvalNode`、`EvalNodeLeaf`、`EvalNodeCompound`、`EvalComp`）、复合对象/列表推断与错误回溯映射。
2. **`rx/analysis/project/constraints` 端到端自举合流（`SH4-F` 大步推进）**：
    - 物理 `git rm` [project/constraints/step_scratch.zig](../../../packages/compiler/src/rx/analysis/project/constraints/step_scratch.zig)（`-61L`），并通过 [constraints.zig](../../../packages/compiler/src/rx/analysis/project/constraints.zig)（`-531L` 至 `525L`）、[flow.zig](../../../packages/compiler/src/rx/analysis/project/flow.zig)（`-164L` 至 `561L`）、[contracts.zig](../../../packages/compiler/src/rx/analysis/project/contracts.zig)（`-68L` 至 `150L`）与 [signatures.zig](../../../packages/compiler/src/rx/analysis/project/signatures.zig)（`-38L` 至 `140L`）把 Ports 初始化、模块控制流与表达式约束收集、`solve` 求解闭环及 `publication`/`base_index` 回传统一接入 `RxExecuteInference` RX/ZX（`project/constraints/infer/` 与 `project/collection/`、`project/ports/`）。
3. **热路径唯一性线性化与峰值 RSS 压降（`12,008 MB -> 236 MB`）**：
    - 收敛 `ExprResult`（4 字段）、`assignment/registration/{workflow,open,right,declared,locate,rebuild,insert,step,batch}`、`graph/expect{,_req,_pub}` 与 `optional/{request,run,advance*,start_cursor,guard_registration,registration_input}`（结构体含列表字段严格控制在 `<= 5` 避免 `frozen.zx` 装箱，拆分热读取状态消除 `zx_weaken_*` `.cap = 0` 触发与 `zxRenew` 重复复制）；
    - 消除 `constraints.zig:pushParsedAttr` `parse_keep` 常驻泄漏，并在 `InferOutcome` / `collect/finish.zx` / `constraints.zig` 透传提交 `solve.outcome.{publication, base_index}`，同步刷新 `Signature` 输入视图。

## 2. 工作量证明（`audit_wave.py --wave-gate`）

- `AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=11`
- **总 Zig 净删行**：`PROD_ZIG: +478 -2838 NET=-2360`（`RATIO=0.1684`、`DEL_FILES=7`：`types.zig`、`expression.zig`、`nodes.zig`、`scope.zig`、`objects.zig`、`sequences.zig`、`step_scratch.zig`）
- **单文件最大 Zig 净增**：`-38 (packages/compiler/src/rx/analysis/project/signatures.zig)`（全部 11 份改动 `.zig` 均为净减，`<= 50`）
- **seed Zig 净变**：`SEED_NET: +0`
- **有效 RX/ZX**：`EFF_RX_ZX: +631 (eff +1325/-694, raw +1948/-1416 net +532, new_files=28, unref=0, micro_wrap=0)`
- **合规**：`ptrCast=-38(+3/-41)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-2(+0/-2)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`

## 3. 实测验证（Tier 1，均在终版源码后执行通过）

1. **`w206-stage1` 增量引导构建与冷冒烟**（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w204-stage2`）：
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w206-stage1/bin/zxc-bootstrap`：**`wall=6.67s max_rss=236MB bin=12.33MB STAGE1_SMOKE=PASS`**（`infer 1936ms, emit 2757ms, write 256ms`；较固定基线 `w204-stage2` `241 MB / 12.47 MB / infer 1977ms`：`max_rss -5 MB`、`bin -0.14 MB`、`infer -41 ms`）。
2. **源码格式、lint 与 Zig 检查**：
    - `./packages/cli/zig-out/bin/zxc fmt --write` 与 `zxc lint` 覆盖 `packages/compiler/src/rx/analysis/{inference,project}` 通过（`facade/model.zx` 为既有 414 行类型汇总未超出自身原有结构）；
    - `zig ast-check` 覆盖改动 `.zig` 通过，`git diff --check` 通过。
3. **编译器与端到端测试**：
    - `packages/compiler`：`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w206-stage1/bin/zxc-bootstrap test`（exit 0，含 `test-rx` / `test-frontend` / `zx-integration-tests`）；
    - `packages/test`：`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w206-stage1/bin/zxc-bootstrap test-rx-inference test-rx-text test-rx-cli test-rx-store-paths test-midend-opt test-ownership-contracts`（exit 0，含 `test-rx-state-app` 8/8、`RX CLI: 11 scenarios passed`、`test-rx-store-paths` 16/16）。
4. **规则检查**：
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve --verbose`（`AUDIT=PASS POW=PASS`）
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）
