# Wave 155 验收档案

> 基线提交：`3269b29d3` · 验收档位：**Tier 2（全量三阶段自编译不动点 + 5 清单逐字节对照 + 3 轮交错冷基准 + 全仓 34 项 `packages/test` 目标）**
> 固定引导器已刷新为 `.zig-cache/verification-tmp/wave155-stage2/bin/zxc-bootstrap`（SHA-256 `1dbe82ba1dfe14ffe027ea6c2199096eac9723f4b5ad1fa287354abeff192140`）。

## 一、本波变更与三轨收口

1. **Track 1（`W2b Phase 2B-1` — `packages/genz`）**：
    - `ViewType` `__zx_origin_*` 裁剪：在 `packages/genz/src/analysis/types/state/{plan.zx,fields.zx,construct/{step,aggregate}.zx}`、`types/shared/decide.zx`、`state/conversion/emit/{aggregate,origin,bind_operand}.zx` 与 `state/resources/conversion.zx` 对内部按值视图省略冗余 `__zx_origin_*` 字段与封送。
    - `Kind.TaggedUnion` `.inlined` 连续平铺与 `Operation.TaggedUnion`：完善 `state/{element_storage,locals/storage,queries/build}.zx`、`types/state/construct/{list,step}.zx`（`[]const views[child]` 准备）与 `state/conversion/{model.zx,prepare/represented.zx,plan/operation.zx,view/query.zx,emit/event.zx}`，新增 `state/conversion/emit/tagged_union.zx`，并在 `packages/test/tests/language/types/tagged_union/codegen_test.zig` 增补代码生成回归用例（保持既有 `executeValue` 与 `.d.zx` 兼容）。
2. **Track 2（`compiler/{rx,zx/modules,inputs,build/resident}` — 物理删档 `-402L`）**：
    - 物理删除 `packages/compiler/src/zx/modules/cache_retention.zig`（`-27L`）与 `packages/compiler/build/resident/lru.zig`（`-61L`），将时钟/保留与 LRU 迁移逻辑吸收进 `inputs/generation.zig` 及 `packages/compiler/src/inputs/module_versions/{classify,select,model,prefix,prepare,suffix,transition}`。
    - 清理 `Scope.rooted()`、`Resident.exact`/`exactAnalysis` 等死路径，并将 `build/generate_parser.zig`（`-131L`）根模块/接口/元数据收集吸收至 `packages/compiler/src/inputs/generation/request/{roots.zx,interfaces.zx,model.zx,run.rx}`。
3. **Track 3（`compiler/src/{library,backends/zig}` — 物理吸收 `-677L`）**：
    - 精简 `packages/compiler/src/library/root.zig`（`-218L`）、`backends/zig/library.zig`（`-185L`）、`backends/zig/modules.zig`（`-175L`）、`backends/zig/cache.zig`（`-61L`）与 `backends/zig/output.zig`（`-38L`），吸收进 `library/admission/{admit.rx,validate_step.rx,link_model.zx}`、`backends/zig/library_publication/{collect,model}.zx` 及 `backends/zig/store_initializers/workflow/{admit.zx,admit_step.rx,application.rx,coverage.zx,current_candidate.zx,model.zx,start_application.zx}`（删除 `advance_application.zx` 与 `select.zx`）。
    - 修复合并收口暴露的两项缺陷：`library.zig:460` `Gateway.assemble` 保留 `File` 默认 `.variants`/`inline_names` 字段显式构造；`library.zig:564` `for (options.initializers, 0..) |*init, i|` 按指针捕获，消除多 Store 应用初始化器切片借用栈变量覆盖缺陷。

## 二、工作量证明与仓库门禁审计

- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`：`AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=20`
    - **总 Zig 净删行**：`-1,079`（`+612 / -1,691`，`RATIO=0.3619`，`DELETED_PROD_ZIG=2`：`packages/compiler/build/resident/lru.zig`、`packages/compiler/src/zx/modules/cache_retention.zig`）
    - **单文件最大 Zig 净增**：`+12`（`packages/compiler/src/zx/modules/parse_cache.zig`，`<= 50`）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX 净变化**：`+80`（有效 `+467/-387`，原始 `+671/-559`，新增 `7` 文件，`unref=0`）
    - **防退化边界**：`ptrCast=-3`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`serve_procs=0`
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
- `.zx` / `.rx` 格式与结构检查：`packages/cli/zig-out/bin/zxc fmt <file> --check` 与 `lint` 检查 `47/47` 修改及新增文件全部通过（`0` 失败）。

## 三、最终树三阶段自编译不动点、清单对照与性能基准

- **Clean-cache 三阶段自编译（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `wave155-stage1`（from `wave154-stage2`，`156.4s`）：SHA-256 `c7030844d7138bcdfb39b384a202b7c50648da4f837a22fcb7f28b7da3ccd006`
    - `smoke_stage1.py`（`main.json` 单清单冒烟）：`10.4s`（`11 entries, 4968 modules, 3700 generated; infer 3791ms, emit 4124ms, write 192ms`，`STAGE1_SMOKE=PASS`）
    - `wave155-stage2`（`157.6s`）：SHA-256 `1dbe82ba1dfe14ffe027ea6c2199096eac9723f4b5ad1fa287354abeff192140`
    - `wave155-stage3`（`157.9s`）：SHA-256 `1dbe82ba1dfe14ffe027ea6c2199096eac9723f4b5ad1fa287354abeff192140`（`FIXED_POINT=EXACT`）
- **5 清单生成产物逐字节对照（`stage2 == stage3`，不含 `.zxc-inputs`）**：
    - `collections`（`73`）、`execution`（`3,935`）、`growth`（`131`）、`host`（`219`）、`main`（`7,754`），合计 **`12,112 / 12,112` 生成文件 100% 一致**（`s1 -> s2` 预期差异仅源于 `wave155-stage1` 首次开启 `__zx_origin_*` `ViewType` 裁剪与 `Kind.TaggedUnion` `.inlined` 布局）。
- **3 轮交错冷 `main.json --partitions 4` 基准**：
    - `wave146-stage2`（固定对比基线）：`(7.96s, 7.98s, 7.95s)` -> 中位 `real=7.96s` / `user=18.96s` / `sys=3.03s`（`infer 3493ms / emit 3627ms / write 311ms`）
    - `wave155-stage2`：`(8.84s, 8.84s, 8.84s)` -> 中位 `real=8.84s` / `user=23.61s` / `sys=3.43s`（`infer 3784ms / emit 4129ms / write 362ms`；墙钟较 `wave146-stage2` `+0.88s`、CPU `+4.65s`，下波配合 `Phase 2B-2` 专项排查累计 CPU 增量）

## 四、最终树包构建与 Tier 2 全量回归（全部钉选 `wave155-stage2`）

- `packages/core`（`zig build -Doptimize=ReleaseSmall`）：PASS
- `packages/dsl`（`zig build -Doptimize=ReleaseSmall`）：PASS
- `packages/pkgs`（`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：PASS
- `packages/compiler`（`zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4`）：PASS（`62.1s`）
- `packages/cli`（`zig build` & `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：PASS
- `packages/test` Tier 2 全量 34 项目标：
    - Batch 0 (`ReleaseSafe`): `test-arena` — PASS
    - Batch A (`ReleaseSmall`, `469.9s`): `test-tagged-union`, `test-ownership-contracts`, `test-owned-collections`, `test-nested-collections`, `test-types-sharding`, `test-immutable-list`, `test-bytes-index`, `test-u64-map`, `test-library-publish` (9/9 PASS)
    - Batch B (`ReleaseSmall`, `311.3s`): `test-rx-runtime`, `test-module-artifacts`, `test-semantic-cache`, `test-persistent-cache`, `test-nominal-origins`, `test-type-merge`, `test-parse-cache`, `test-type-validation`, `test-library-initializers`, `test-rx-inference` (10/10 PASS)
    - Batch C (`ReleaseSmall`, `417.2s`): `test-expression-bindings`, `test-library-link`, `test-library-codec`, `test-module-generation`, `test-cache-codec`, `test-rx-task-output`, `test-reduce-floating`, `test-filter-traces`, `test-map-traces`, `test-verification` (10/10 PASS)
    - Batch D (`ReleaseSmall`, `53.7s`): `test-rx-store-paths`, `test-rx-state-app`, `test-watch-recovery`, `test-rx-watch` (4/4 PASS)
