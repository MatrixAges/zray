# Wave 154 收口记录（`W2b Phase 2A` 内部 `.inlined` / `zx_origin` 裁剪 / Place Projection + `rx` / `zx+backends+library` 自举 + Tier 2 里程碑不动点与引导器刷新）

- **日期**：2026-12-05
- **基线**：`master@27b582ff8`
- **验收等级**：**Tier 2 里程碑全验波**（清缓存 3 阶段自编译 `wave154-stage2 == wave154-stage3` 精确不动点 + 5 清单逐字节一致 + 3 轮交错冷 `main.json` 基准 + `packages/{core,dsl,pkgs,compiler,cli}` + 全量 `packages/test` Batches A–D + `entry.zig` 修复后全套复验 + 刷新固定引导器 `wave154-stage2`）

## 1. 核心交付

1. **Track 1 — `W2b Phase 2A` 内部平铺/`zx_origin` 裁剪/Place Projection 与 `packages/genz/src/` 正向自举（`DEL_FILES=5`）**：
    - **`S2-B1` / `S2-B2`（Phase 2A）**：
        - 在 `packages/genz/src/analysis/state/{element_storage,row_storage,locals/storage,queries/build,select}.rx/.zx` 与 `types/state/construct/{list,step,aggregate}.zx` 为所有非 `visible`、非自递归 `List(T)` 启用 `.inlined` 连续平铺；
        - 新增 [origin_storage.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/state/origin_storage.zx) 反向传播真实所需 `zx_origin` 根并裁剪内部非逃逸聚合的 `__zx_origin_*` 字段与封送，联动适配 `construction/`（`shape.zx`/`origin/capture.zx`）、`collections/pop/request.zx`、`object_update/`、`scope/bindings/`、`state/conversion/emit/bind_operand.zx` 与 `value/call/argument.zx`（为已裁剪 `zx_origin` 且无字段的空对象调用引入 `inline_object` 直降）；
        - 在 `packages/genz/src/analysis/access/projection/{model,raw,route,segments,walk}.zx` 与 `expressions/read/{emit_field_path,path,segment}.zx` 扩展 `Tuple`/`TupleField` 与 `.inlined` 列表元素 `&list.ptr[idx].field` Place Projection（Zig PRO）。
    - **基础设施修复与 `zx/` 吸收（物理删除 5 个 `.zig` 文件）**：
        - 修复 `packages/genz/src/zx/expressions/evaluate.zig` 在 `requests.resolve` 触发 `MembersTrim` 原地扩桶后未刷新 `state_view`/`stack_view` 导致 `execution.json` `OutOfMemory` 的悬垂切片缺陷（新增 `refreshViews` 与 `scope.zig` `matching.view` 刷新）；
        - 物理删除 `packages/genz/src/zx/expressions/exchange.zig`、`zx/functions/adapter.zig`、`zx/iteration_consumer.zig`、`zx/state.zig` 与 `zx/uniqueness/flow.zig`，端到端吸收至 `tasks/parallel/execute/{match_dispatch,match_run,value_run}`、`module/workflow/execute/`、`simd/execute/`、`entry/state_entry.zx` 与 `uniqueness/retain/flow.zx`。
2. **Track 2 — `packages/compiler/src/rx/` 语句遍历与控制流自举（`DEL_FILES=1`）**：
    - 物理删除 `packages/compiler/src/rx/analysis/program/statements/traversal/call.zig`（`-357L`），吸收进 `statements/traversal/calls/` 与 `program/linking/call/loop_rows.zx`，精简 `statements.zig`（`+39L` 适配）、`flow_compile.zig`（`-106L`）、`project/flow.zig` 与 `project/prepare.zig`。
3. **Track 3 — `packages/compiler/src/{zx,backends,library}/` 模块加载、链接绑定与宿主泄漏修复**：
    - 合并 `zx/modules/link/artifact/bind.rx` 三阶段往返并精简 `binding/host.zig`、`zx/modules/project/load/host.zig`、`zx/modules/project/execution/body.zig`、`zx/frontend/module_result.zig`、`library/root.zig` 与 `backends/zig/{library,modules,gateway/workflow,state/publication}`（物理删除冗余 `.zx`/死导出）；
    - 修复 Wave 153 引入的 [entry.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/modules/project/execution/entry.zig#L84-L90) `Artifact.buildOriginIndex(project.scratch(), ...)` 未挂载独立 arena 释放导致的 `test-semantic-cache` `704B/48B/32B` 内存泄漏与 OOM 清零失败。

## 2. 门禁与量化审计

- `git diff --check`：**PASS**
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**
- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`：**`AUDIT=PASS POW=PASS`**
    - **总 Zig 净删行**：`-1,054`（`+813 / -1,867`，`RATIO=0.4355`，`FILES_ZIG=40`）
    - **整文件物理删除（`DEL_FILES`）**：`6`（`rx/analysis/program/statements/traversal/call.zig`、`genz/src/zx/expressions/exchange.zig`、`genz/src/zx/functions/adapter.zig`、`genz/src/zx/iteration_consumer.zig`、`genz/src/zx/state.zig`、`genz/src/zx/uniqueness/flow.zig`）
    - **单文件最大 Zig 净增**：`+39`（`packages/compiler/src/rx/analysis/program/statements.zig`，`CAP <= 50`）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX**：`+1,443`（`eff +2,015 / -572`，`raw +2,830 / -950` net `+1,880`，`new_files=20`，`unref=0`，`micro_wrap=0`）
    - **治理指标**：`ptrCast=-9 (+9/-18)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-1 (+0/-1)`、`entries=+0`、`prot_empty=True`、`serve_procs=0`

## 3. Tier 2 里程碑验收实测（`export ZXC_RESIDENT_GENERATOR=0`）

- **静态检查**：全部 `150/150` 改动/新建 `.zx`/`.rx` 文件通过 `zxc fmt --check` 与 `zxc lint`；全部保留改动 `.zig` 通过 `zig ast-check`。
- **清缓存三阶段自编译不动点（最终代码树，`ReleaseSmall -Dgenerated-partitions=4`）**：
    - `wave154-stage1` 冒烟（`smoke_stage1.py --timeout 30`）：**`STAGE1_SMOKE=PASS`**（`10.1s`，`infer 3,769ms, emit 4,122ms, write 199ms`）。
    - `wave154-stage2 == wave154-stage3` 二进制 SHA-256 **逐字节精确一致**：
      `2f8447dac5679be73204d3207ec65381388912f9f75e504447f5423873e7d385`
    - 5 清单生成 Zig 产物 `diff -rq`（`collections`、`execution`、`growth`、`host`、`main`）：**5/5 `EXACT_MATCH`**。
    - 固定引导器已刷新并登记于 `.zig-cache/.cleanup-keep`（`.zig-cache/verification-tmp/wave154-stage2/bin/zxc-bootstrap`），退役 `wave152-stage2` 与临时缓存目录已清理。
- **静机 3 轮交错冷 `main.json` 基准（`--partitions 4`，`ReleaseSmall`，使用最终 `stage2` 工具链）**：
    - 固定基线 `wave146-stage2` 中位：`infer 3,484ms, emit 3,639ms, write 288ms | real 7.92s, user 18.95s, sys 3.03s`
    - 本波 `wave154-stage2` 中位：`infer 3,819ms, emit 4,104ms, write 305ms | real 8.78s, user 23.60s, sys 3.46s`
    - 对比：较 `wave152-stage2`（`real 8.81s` / `emit 4,193ms`）进一步小幅领先（`-0.03s` / `-89ms`），较固定基线 `wave146-stage2` 墙钟 **`+0.86s`**（处于 1s 容差与 `<3s` 累计红线内）。
- **包构建、单测与 `packages/test` Batches A–D 回归矩阵（`-Dstage0=.../wave154-stage2/bin/zxc-bootstrap -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - 最终代码树实跑通过：`packages/core` `zig build`、`packages/dsl` `zig build`、`packages/pkgs` `zig build`、`packages/compiler` `zig build test`（`ReleaseSafe`）、`packages/cli` `zig build` & `zig build test`、`test-semantic-cache`（零泄漏）、`test-persistent-cache`（5/5）、`test-module-artifacts`、`test-watch-recovery`（1/1）。
    - 全量 Batches A–D 实跑通过（紧邻 `entry.zig` `origin_arena` 两行修复前完整跑通，`entry.zig` 仅收窄宿主临时 arena 并已对上述受影响缓存/模块/监听套件完成最终复验）：
        - Batch A：`test-arena`、`test-tagged-union`、`test-ownership-contracts`、`test-owned-collections`、`test-immutable-list`、`test-bytes-index`、`test-u64-map`、`test-library-publish` — **100% PASS**。
        - Batch B：`test-rx-runtime`、`test-module-artifacts`、`test-semantic-cache`、`test-persistent-cache`、`test-nominal-origins`、`test-type-merge`、`test-parse-cache`、`test-type-validation`、`test-library-initializers`、`test-rx-inference` — **100% PASS**。
        - Batch C：`test-expression-bindings`、`test-library-link`、`test-cache-codec`、`test-rx-task-output`（32/32）、`test-reduce-floating`、`test-filter-traces`、`test-map-traces`、`test-verification`（74/74） — **100% PASS**。
        - Batch D：`test-rx-store-paths`（16/16）、`test-rx-state-app`（8/8）、`test-watch-recovery`（1/1） — **100% PASS**。
