# Wave 153 收口记录（`W2b Phase 1` + `genz` / `rx` / `zx+backends` 正向自举）

- **日期**：2026-12-04
- **基线**：`master@86a3f36d9`
- **验收等级**：**Tier 1 常规快迭代波**（增量编译 `stage1` + `smoke_stage1.py` 冒烟 + `-Dgenerated-partitions=4` 下的 `compiler test`/`pkgs`/`cli build+test` + 7 项 `packages/test` 定向套件 + CLI Node 集成测试；继续钉选 `wave152-stage2` 引导器，留待下一波 `W2b Phase 2` 执行 Tier 2 三阶段不动点与刷新引导器）

## 1. 核心交付

1. **Track 1 — `W2b Phase 1` 分区桥扩容与 `packages/genz/src/` 正向自举（`DEL_FILES=2`，净减 `-373L`）**：
    - **`S2-B2.2`（Phase 1）**：升级 [bridge.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/build/partition/bridge.zig)（`+17L`），废除 `take0..take6` 6 参数上限（扩至 `take0..take16`）并将 `invoke` 改写为通用 `@call(.always_inline, ...)`，保留 `callconv(.c)` 指针元组 ABI；同步在 [todos_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_diagnosis.md) 实盘关闭已被 Zig `0.17.1` `.auto` 替代的 `S2-B1.3`（`field_order.zx`），并将 `W2b` 拆分为本波 Phase 1 与 Wave 154 Phase 2。
    - 物理删除 `packages/genz/src/zx/aggregate.zig`（`-67L`）与 `packages/genz/src/zx/expressions/regular.zig`（`-20L`）：将 `.Object`/`.ValueObject` 降级吸收进 `tasks/parallel/execute/object_*`（经 `LowerParallel` 与 `requests.zx` `observe` 回执，移除冗余 `ObjectUpdateExpression` facade 入口），并将常规恢复循环并入 `zx/expressions/evaluate.zig`（`-124L`）。
    - 在 `analysis/functions/body/execute/` 合并 `Statements` 与 `PredicateClose` 协程状态，精简 `zx/functions/body.zig`（`-89L`）与 `zx/module/execution/frame.zig`（`-93L`）；严格清理纯 Zig->Zig 搬运（保留 `iteration_value/types.zig`、`scope/reuse.zig`）。
2. **Track 2 — `packages/compiler/src/rx/` 控制器写入与推理收敛（`DEL_FILES=1`，净减 `-305L`）**：
    - 物理删除 `packages/compiler/src/rx/analysis/program/control/writer.zig`（`-168L`，`-1 commit_fn`、`-1 switch (kind)`）：将 `ControlStorage` 初始化、块游标推进、`publishConstants`/`parallelBranch`/`commit`/`commitCase` 吸收至 `program/control/write/*.zx` 与 `program/statements/traversal/`（经 `RxExecuteStatements` 累积 16 列控制表），同步精简 `program/statements.zig`（`-17L`）与 `program.zig`（`+24L`）。
    - 在 `inference/scope/read.rx` 吸收 `bindings/require.rx` 并移除冗余 `RxRequireBindingValue` facade 入口（`inference/bindings.zig` `-18L`）；移除 `inference/unify/` `MergeAction` 枚举分支，精简 `inference/types.zig`（`-131L`，`-1 op_switch`），零 Zig->Zig 搬运。
3. **Track 3 — `packages/compiler/src/{zx,backends}/` 类型隔离、绑定输入与后端循环吸收（`DEL_FILES=2`，净减 `-421L`）**：
    - 物理删除 `packages/compiler/src/zx/modules/artifact/type_builder.zig`（`-113L`）：将 `OriginIndex`/`TypeBuilderIsolate`/`applyTypes`/`applyBindings` 合入 `ArtifactExtract`（`zx/modules/artifact/prepared/`），精简 `artifact.zig`（`+2L`）与 `entry.zig`（`-2L`）。
    - 物理删除 `packages/compiler/src/zx/modules/binding/input.zig`（`-117L`）：移除冗余 `Storage`/`Lists`/`MemberView` 包装并简化 `zx/modules/binding/delivery/`，精简 `binding.zig`（`-64L`）与 `project/execution/delivery/frame.zig`（`-35L`）。
    - 将 `backends/zig/modules.zig` `Frame.commit` 缓存复用的 `heads`/`previous` 链表追踪吸收进 `backends/zig/function_sources/updates/`（`-11L`）；将 `backends/zig/library.zig` 中的 `StoreInitializerSelection`/`Validation` 宿主校验并入 `ApplicationInitializerWorkflow`（`backends/zig/store_initializers/workflow/`，`-83L`）。（核实 `build/resident/files.zig:9` 引用 `compiler.cache_retention` 后保留 `zx/modules/cache_retention.zig`。）

## 2. 门禁与量化审计

- `git diff --check`：**PASS**
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**
- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`：**`AUDIT=PASS POW=PASS`**
    - **总 Zig 净删行**：`-1,099`（`+615 / -1,714`，`RATIO=0.3588`，`FILES_ZIG=25`）
    - **整文件物理删除（`DEL_FILES`）**：`5`（`rx/analysis/program/control/writer.zig`、`zx/modules/artifact/type_builder.zig`、`zx/modules/binding/input.zig`、`genz/src/zx/aggregate.zig`、`genz/src/zx/expressions/regular.zig`）
    - **单文件最大 Zig 净增**：`+24`（`packages/compiler/src/rx/analysis/program.zig`，`CAP <= 50`）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX**：`+1,173`（`eff +1,416 / -243`，`raw +2,034 / -307` net `+1,727`，`new_files=17`，`unref=0`，`micro_wrap=0`）
    - **治理指标**：`ptrCast=-3 (+12/-15)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=-1`、`cg_store=+0`、`op_switch=+0 (+2/-2)`、`entries=+0`、`prot_empty=True`、`serve_procs=0`

## 3. Tier 1 验收实测（`export ZXC_RESIDENT_GENERATOR=0`）

- **静态检查**：全部 `79` 个改动/新建 `.zx`/`.rx` 文件通过 `zxc fmt --check` 与 `zxc lint`（`FMT_LINT_BAD=0`）；全部修改 `.zig` 通过 `zig ast-check`。
- **`stage1` 构建与冒烟**（`-Dstage0=../../.zig-cache/verification-tmp/wave152-stage2/bin/zxc-bootstrap`）：
    - `packages/compiler` `zig build bootstrap-stage -Doptimize=ReleaseSmall`：`exit=0`。
    - `python3 scripts/smoke_stage1.py --timeout 30`：**`STAGE1_SMOKE=PASS`**（`11.4s`，11 entries / 4,960 modules analyzed / 3,693 generated；`infer 3,940ms, emit 4,665ms, write 200ms`）。
- **分区包构建与单测（`-Dgenerated-partitions=4`）**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4`：`exit=0`。
    - `packages/pkgs` `zig build -Doptimize=ReleaseSmall`：`exit=0`。
    - `packages/cli` `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4` & `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4`：`exit=0`。
- **定向 `packages/test` 套件（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `test-rx-inference`、`test-library-link`、`test-library-initializers`、`test-tagged-union`、`test-expression-bindings`、`test-rx-runtime`、`test-rx-task-output`（32/32 PASS，15.5s）：**7/7 PASS**。
- **CLI Node 集成测试（`./packages/cli/zig-out/bin/zxc`）**：
    - `packages/test/tests/rx/cli/store_paths_test.ts`：**16/16 PASS**（516.8ms）。
    - `packages/test/tests/rx/cli/watch_test.ts`：**1/1 PASS**（19.45s）。
