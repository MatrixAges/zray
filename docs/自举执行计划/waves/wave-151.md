# Wave 151 收口记录（`emit` 退因根治定位 + `W2a` 双布局清理 + `rx` / `inference` 自举）

- **日期**：2026-12-04
- **基线**：`master@355fb9d00`
- **验收等级**：**Tier 1 常规快迭代波**（`w151-stage1` `ReleaseSmall -Dgenerated-partitions=4` 增量编译 + `smoke_stage1.py` 单清单冒烟 + `packages/core` `ReleaseSmall` + `packages/pkgs` `ReleaseSmall` + `packages/compiler` `test-rx` [`ReleaseSmall`] & `test` [`ReleaseSafe`]）

## 1. 核心交付

1. **Track 1 — `wave150` `emit` 退化根因定位、`W2a` 旧双布局清理与死代码清理（`packages/core`, `packages/genz`, `packages/compiler/src/{zx,backends/zig,root.zig}`）**：
    - **性能退化完整根因定位**（实测剖析 `library.create` `main.json --partitions 4` 并对比 `wave146-stage2` 与 `wave150-stage2` 生成产物）：
        - 分阶段计时：`uniqueness=3,330ms`、`types+entries=5,908ms`（`TypeDefinitions.build executeValue=4,129ms`、`typeDecls=5,739ms`），而 3,671 个 `funcFiles` 并行生成仅耗时 `590ms`。
        - 生成源码对比：`wave146` 生成 147,473,235 字节（`0` 处 `fromSlice(`），而 `wave150` 生成 164,402,980 字节（`7,421` 处 `zxReserveExclusive`、`168,961` 处 `fromSlice(`）。根本原因在于 `state/select.rx` 对含列表成员记录（`Fields`、`Bindings`、`Origins`、`Passed`、`Shared`、`Table`，全仓共 444 处构造点，其中 71 处位于 `while` 循环体）仍使用 16B `[]const T` 装箱切片字段而不保留 `.cap`；`wave146` 依靠堆上负偏移 `ZxHeader` 跨 `plain` 视图继续 amortized $O(1)$ 扩容，而 `wave150` 去除 `ZxHeader` 后，每次循环追加均经 `fromSlice(..., 0)` 初始化为 `cap = 0`，迫使 `zxReserveExclusive` 每步退化为 $O(N^2)$ `alloc + @memcpy` 并经 `.view()` 丢弃 `.cap`。
        - 依 90 分钟 / 3 次压缩硬上限与“不混开长耗时调优与全量重编译”红线，将 `state/select.rx` 含列表记录拆箱 / 循环列表标量化修复与 Tier 2 刷引导器明确排入 **Wave 152**。
    - **清理 `stage0` `.items`/`.storage` 过时双布局桥**：`packages/core/src/{columns,facade_view}.zig`（`-7L`）、`packages/genz/src/zx/auxiliary.zig`。
    - **清除全链路 verified 0 调用死代码与重导出**：`core/src/{syntax,root,ir,memory/{root,column_transfer,rows},expression_table/storage,function_table/storage}.zig`、`genz/src/root.zig`、`compiler/src/root.zig`、`compiler/src/backends/zig/cache.zig`、`compiler/src/zx/{frontend,frontend/format_xml,ir/validate,analysis/constants/input,modules/{nominal_origins,package_scope,project,project/target/host,source_index}}.zig`。
2. **Track 2 — `packages/compiler/src/rx/analysis/inference/` 与 `project/constraints` 自举（`EFF_RX_ZX=+261`, `DEL_FILES=2`）**：
    - 消除 `inference/unify/` 多轮 `.PushAlignment` / `.DescribeFields` / `.Step` 乒乓，引入 `merge.rx` 内部 `<Loop>`、`start.rx`、`align_fields.rx`、`alignment_names.zx` 与 `publish_effect.zx`，物理删除 `alignment_request.zx`。
    - 单次 `FieldAccess` 合并为 `fields/{read_view.rx,site_from_view.zx}` 并经 `execution_facade/{facade.rx,inference.zx}` 直达；将约束监视表规划吸收进 `inference/watchlist/{model.zx,plan.zx}`（`RxWatchlistPlan`）。
    - 物理删除 2 个 `.zig` 文件：`packages/compiler/src/rx/analysis/inference/occurs_state.zig`（`-27L`）与 `packages/compiler/src/rx/analysis/project/constraints/watchlist_target.zig`（`-42L`），并净删 `types.zig`（`-170L`）、`bindings.zig`（`-30L`）、`nodes.zig`（`-29L`）、`constraints.zig`（`-24L`）等。
3. **Track 3 — `packages/compiler/src/rx/` 顶层与流程自举（`EFF_RX_ZX=+167`, `NET=-425L`）**：
    - 新增/吸收 `rx/schema/attribute/find.zx`（`RxFindAttribute`）、`rx/analysis/project/source_graph/cycle_edge.zx`（`RxSourceGraphCycleEdge`）、`rx/analysis/result_name/resolve_node.zx`（`RxResultNameNode`）、`rx/analysis/store/{layout,initializer}` 与 `rx/analysis/gateway/limits.zx` 至既有 `rx/facade` 与 `rx/analysis/facade`。
    - 清理 `rx/modules.zig`（`-175L`）、`rx/root.zig`（`-40L`）、`rx/analysis/call/library_bindings.zig`（`-23L`）、`rx/analysis/call.zig`（`-22L`）、`rx/analysis/project/source_graph/model.zig`（`-22L`）、`rx/steps.zig`（`-21L`）、`rx/analysis/project/prepare.zig`（`-20L`）等 0 调用冗余与单调转发。

## 2. 门禁与量化审计

- `git diff --check`：**PASS**
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**
- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`：**`AUDIT=PASS POW=PASS`**
    - **总 Zig 净删行**：`-1,028`（`+401 / -1,429`，`RATIO=0.2806`，`FILES_ZIG=58`）
    - **整文件物理删除（`DEL_FILES`）**：`2`（`packages/compiler/src/rx/analysis/inference/occurs_state.zig`、`packages/compiler/src/rx/analysis/project/constraints/watchlist_target.zig`）
    - **单文件最大 Zig 净增**：`+37`（`packages/compiler/src/rx/analysis/project/constraints/watchlist_run.zig`，`CAP <= 50`）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX**：`+428`（`eff +754 / -326`，`new_files=11`，`unref=0`，`micro_wrap=0`）
    - **治理指标**：`ptrCast=-3 (+9/-12)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=-1 (+0/-1)`、`entries=+0`、`prot_empty=True`、`serve_procs=0`

## 3. Tier 1 验证实测（`export ZXC_RESIDENT_GENERATOR=0`）

- 全部变更/新建 `.rx`/`.zx` 通过 `./packages/cli/zig-out/bin/zxc fmt --check` & `lint`：**`FMT_LINT=PASS`**；全部保留修改 `.zig` 通过 `zig ast-check`：**PASS**。
- `packages/core`（`zig build -Doptimize=ReleaseSmall`）：**PASS**。
- `packages/pkgs`（`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../wave150-stage2/bin/zxc-bootstrap`）：**PASS**（`PKGS_BUILD=PASS`）。
- `packages/compiler` `bootstrap-stage`（`ReleaseSmall -Dgenerated-partitions=4` 产出 `w151-stage1` 并随后清理）：**`STAGE1_BUILD=PASS`**。
- `python3 scripts/smoke_stage1.py --bin .../w151-stage1/bin/zxc-bootstrap --timeout 30`：**`STAGE1_SMOKE=PASS`**（`16.1s`，`main.json`，`infer 3561ms, emit 10094ms, write 206ms`）。
- `packages/compiler` `zig build test-rx -Doptimize=ReleaseSmall -Dgenerated-partitions=4` 与 `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4`：**`COMPILER_TESTS=PASS`**（全数通过）。
