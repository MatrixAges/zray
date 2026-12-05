# Wave 156 验收档案

> 基线提交：`98141659a` · 验收档位：**Tier 2（全量三阶段自编译不动点 + 5 清单逐字节对照 + 3 轮交错冷基准 + 全仓 34 项 `packages/test` 目标）**
> 固定引导器已刷新为 `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）。

## 一、本波变更与三轨收口

1. **Track 1（`W2b Phase 2B-2a` — `packages/genz/src/analysis`, `packages/core/src`, `packages/test`）**：
    - 在 `packages/genz/src/analysis/state/frozen.zx` 解除 `built` 对象的 `count >= 6 && has_list` 装箱上限（保留只读 `!built` 外部输入装箱与 `element_storage.zx` `!visible_row` 直至 `Phase 2B-2b + 2B-3` 与 `abi_types` 原子翻转，避免在 `[]const *const zx_type_*` 边界触发 $O(N)$ `Abi -> State` 堆分配与 1 KiB `FixedBufferAllocator` OOM）。
    - 在 `packages/genz/src/analysis/state/conversion/` 补齐 `Mode.AbiView` 与 `Mode.ViewAbi` 转换模式（`model.zx`、`plan/{operation,count,child_mode}.zx`、`view/query.zx`、`resources/conversion.zx`、`emit/{aggregate,bind_operand,enter,outbound,rows/prepare}.zx`）。
    - 在 `packages/core/src/memory/{rows,reference_rows}.zig`（各 `+9L`、`-6 @ptrCast`）、`packages/core/src/columns.zig`（`+10L`）与 `packages/genz/src/zx/{members,auxiliary,construction/publication,value_call/locals}.zig` 落地编译期 `*const T` / 按值 `T` 双兼容，并在 `packages/test/tests/language/types/tagged_union/codegen_test.zig` 增补内部平铺列表与 7 字段构造对象回归用例（`6/6 PASS`）。
2. **Track 2（`packages/genz/src/{zx,analysis}` — 物理删档 `-303L`）**：
    - 物理删除 `packages/genz/src/zx/tasks/worker.zig`（`-228L`）与 `packages/genz/src/zx/modules/signature.zig`（`-71L`），移除 `ExecuteTaskWorker`、`ExecuteSortWorker` 与 `FunctionContextPrepare` 门面操作并删除 `tasks/worker/execute/run.rx`、`sorting/worker/execute/run.rx`。
    - 将任务/排序工作器执行融合进 `ExecuteTaskStart` 与 `ExecuteTransform`，将函数签名原型生成融合进 `module/workflow/execute/signature/prototype*.rx`（消除 `.SignaturePrototype` 宿主步骤），并将 `function_analysis/generated.zig`、`uniqueness/row_output.zig`、`names.zig` 中的手动保留循环吸收至 `generated_genz_exports`。
3. **Track 3（`packages/compiler/src/zx/{modules,analysis}` — 物理吸收 `-794L`）**：
    - 将 `ConstantInput` 吸收至 `zx/modules/source_signature/declarations.rx`（移除 `frontend_modules_facade` 对应操作与 `zx/analysis/constants/input.zig` 封送包装），将交付目标分类 `DeliveryTarget` 吸收至 `zx/modules/project/execution/delivery/binding_publication.zx`（`delivery/frame.zig` `-113L`）。
    - 精简 `zx/modules/project/execution/{body,entry}.zig`、`load/host.zig`、`target/host.zig`、`semantic_cache{,/native,/restoring/run}.zig`、`compiled/host/root.zig`、`link/artifact/binding/host.zig` 等 12 个宿主适配文件，并修复 `semantic_cache.zig:138` 数组切片显式转换以适配 `cli` 调用路径。

## 二、工作量证明与仓库门禁审计

- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`：`AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=32`
    - **总 Zig 净删行**：`-1,059`（`+797 / -1,856`，`RATIO=0.4294`，`DELETED_PROD_ZIG=2`：`packages/genz/src/zx/modules/signature.zig`、`packages/genz/src/zx/tasks/worker.zig`）
    - **单文件最大 Zig 净增**：`+36`（`packages/genz/src/zx/transform/execution.zig`，`<= 50`）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX 净变化**：`+363`（有效 `+564/-201`，原始 `+776/-366`，新增 `7` 文件，`unref=0`，`micro_wrap=0`）
    - **防退化边界**：`ptrCast=-17`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-1`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`serve_procs=0`
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
- `.zx` / `.rx` 格式与结构检查：`packages/cli/zig-out/bin/zxc fmt <file> --check` 与 `lint` 检查 `57/57` 修改及新增文件全部通过（`0` 失败）。

## 三、最终树三阶段自编译不动点、清单对照与性能基准

- **Clean-cache 三阶段自编译（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `wave156-stage1`（from `wave155-stage2`，`156s`）：SHA-256 `85291c2072bd7474a785ab4cf93df8314ab9ce5d35d81742260600982ba9e2cf`
    - `smoke_stage1.py`（`stage1`）：`10.0s`（`infer 3732ms, emit 4134ms, write 194ms`，`STAGE1_SMOKE=PASS`）
    - `wave156-stage2`（`159s`）：SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`
    - `smoke_stage1.py`（`stage2`）：`10.6s`（`infer 3867ms, emit 4608ms, write 189ms`，`STAGE1_SMOKE=PASS`）
    - `wave156-stage3`（`160s`）：SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`（`FIXED_POINT=EXACT`）
- **5 清单生成产物逐字节对照（`stage2 == stage3`，不含 `.zxc-inputs`）**：
    - `collections`（`73`）、`execution`（`3,942`）、`growth`（`131`）、`host`（`219`）、`main`（`7,749`），合计 **`12,114 / 12,114` 生成文件 100% 一致**。
- **3 轮交错冷 `main.json --partitions 4` 基准**：
    - `wave146-stage2`（固定对比基线）：`(7.97s, 7.91s, 7.94s)` -> 中位 `real=7.94s` / `user=18.96s` / `sys=2.87s`（`infer 3485ms / emit 3632ms / write 296ms`）
    - `wave156-stage2`：`(9.37s, 9.37s, 9.36s)` -> 中位 `real=9.37s` / `user=24.41s` / `sys=3.23s`（`infer 3875ms / emit 4586ms / write 331ms`；单波较 `wave155-stage2` `+0.53s` 墙钟 / `+0.80s` CPU 处 1s 容差内，相对固定基线 `wave146-stage2` 累计 CPU `+5.45s`，待 `W2b` 完结后单开性能调优波定位消除）。

## 四、最终树包构建与 Tier 2 全量回归（全部钉选 `wave156-stage2`）

- `packages/core`（`zig build -Doptimize=ReleaseSmall`）：PASS
- `packages/dsl`（`zig build -Doptimize=ReleaseSmall`）：PASS
- `packages/pkgs`（`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：PASS
- `packages/compiler`（`zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4`）：PASS
- `packages/cli`（`zig build` & `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：PASS
- `packages/test` Tier 2 全量 34 项目标：
    - Batch 0 (`ReleaseSafe`): `test-arena` — PASS
    - Batch A (`ReleaseSmall`): `test-tagged-union` (6/6), `test-ownership-contracts`, `test-owned-collections`, `test-nested-collections`, `test-types-sharding`, `test-immutable-list`, `test-bytes-index`, `test-u64-map`, `test-library-publish` (9/9 PASS)
    - Batch B (`ReleaseSmall`, `303s`): `test-rx-runtime`, `test-module-artifacts`, `test-semantic-cache`, `test-persistent-cache`, `test-nominal-origins`, `test-type-merge`, `test-parse-cache`, `test-type-validation`, `test-library-initializers`, `test-rx-inference` (10/10 PASS)
    - Batch C (`ReleaseSmall`, `418s`): `test-expression-bindings`, `test-library-link`, `test-library-codec`, `test-module-generation`, `test-cache-codec`, `test-rx-task-output`, `test-reduce-floating`, `test-filter-traces`, `test-map-traces`, `test-verification` (10/10 PASS)
    - Batch D (`ReleaseSmall`, `54s`): `test-rx-store-paths`, `test-rx-state-app`, `test-watch-recovery`, `test-rx-watch` (4/4 PASS)
