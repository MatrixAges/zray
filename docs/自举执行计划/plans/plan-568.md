# Plan 568: `DX-26` + `AR-8` — `.omit`/`.pick` 零拷贝下推与表达式级 `Match`/`UnionMatch`/`Conditional` `reference_storage` 块级收口

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-26`、`AR-8`
> 前置：`Wave 567`（`14f2cde29`）已提交推送，固定 `stage0`：`.zig-cache/verification-tmp/w567-stage3/bin/zxc-bootstrap`（SHA-256 `14e157f6f719097e24ecaf52fd20f330a9212c3516c70242ca12835d38812373`，`14.28 MB`，空闲 3× `smoke_stage1.py` `11.27s / 11.26s / 11.44s`，均值 `11.32s`，峰值 RSS `428–432 MB`）。
> 门禁：`--diagnosis-gate`（纯编译器/`genz` 零拷贝与栈帧优化波，严守 `AR-31` 不混杂删 Zig 迁移；零新公开语法、`SEED_NET <= 0`、`unref == 0`、`REPO_RULES=PASS`、`AUDIT=PASS`、三阶段逐字节不动点并确保空闲 3× `smoke_stage1.py <= 12.0s / <= 1200 MB` 不回退且拉开余量）。
> 策略：`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`），经轻量 `codex-worker` 转发 `run_codex.sh` 并发推进 3 条严格互斥 `--owns` 轨道，全部 `zig build`、测试、三阶段自编译与收口由主控串行执行。

---

## 并发执行轨道

- [x] **Track 568A（`DX-26(2)` + `AR-8`：表达式级 `UnionMatch` / `Match` / `Conditional` `reference_storage` 块级收口与调试栈帧缩减）**
    - **OWNS**: `packages/genz/src/analysis/lower_state/emit`, `packages/genz/src/analysis/expressions/tagged_union`, `packages/genz/src/analysis/match`, `packages/genz/src/analysis/expressions/evaluate/conditional`, `packages/genz/src/analysis/expressions/evaluate/conditional.zx`, `packages/genz/src/analysis/expressions/evaluate/conditional_run.rx`, `packages/genz/src/analysis/expressions/evaluate/conditional_publication.zx`, `packages/genz/src/analysis/tasks/parallel/execute/match_run.rx`, `packages/genz/src/analysis/tasks/parallel/execute/model.zx`, `packages/test/tests/ownership/zc5_dx26_ref_scope_test.zig`
    - 在 `lower_state/emit/` 抽出统一原语 `scope_references.zx`：无新增 `reference_storage` 时零开销直返；有新增时截断 `emit.lower.reference_storage` 并仅在该分支内用带标签 Zig 块声明 `var state_reference_N = undefined;` 再 `break :blk value`。
    - 在 `expressions/tagged_union/`（`UnionMatch` 各分支及 fallback）、`match/`（表达式级 `Match` 各分支及 fallback）与 `expressions/evaluate/conditional/`（`Conditional` `yes`/`no` 分支）全链路记录 `reference_base` 并在分支结束时收口，消除冷分支槽位逃逸到函数顶层导致的 `Debug` `_memset(0xaa)` 与栈帧膨胀。
    - 新增 `packages/test/tests/ownership/zc5_dx26_ref_scope_test.zig` 覆盖 `Match`/`UnionMatch`/`Conditional` 冷分支槽位不提升断言、`Debug`/`ReleaseSafe` 执行正确性与代表性多分支函数栈帧校验。

- [x] **Track 568B（`DX-26(1)` 前端：`.omit`/`.pick` 零冗余求值顺序与对象展开融合）**
    - **OWNS**: `packages/compiler/src/zx/analysis/analyzer/expressions/selection`, `packages/compiler/src/zx/analysis/analyzer/expressions/objects`
    - 在 `expressions/selection/build.zx` 对纯可复用目标的字段投影不再写入冗余 `evaluation: copy(result.values)`（改为 `evaluation: []`），解除对 `genz` SROA 与 `object_update` 匹配的阻断；核查 `selection/reusable.zx` 使无副作用嵌套字段链（如 `a.b.omit("c")`）免包额外 `Scope`。
    - 在 `expressions/objects/spread.zx` 对无副作用内联 `Object` 展开（如 `{ ...read_base.omit("emit"), action }`）直接吸收其字段值表达式，避免物化中间 `.omit`/`.pick` 对象后再逐字段二次投影。

- [x] **Track 568C（`DX-26(1)` + `AR-8` 后端：`genz` 只读 `.omit`/`.pick` 零拷贝下推、嵌套 SROA 与大值借用收紧）**
    - **OWNS**: `packages/genz/src/analysis/inline`, `packages/genz/src/analysis/state/borrowing`, `packages/test/tests/ownership/zc5_dx26_omit_pick_test.zig`
    - 泛化 `analysis/inline/sroa/`：支持嵌套 `.omit`/`.pick` `Object` 实参（含 `{ emit: ..., source: x.omit("emit") }` 嵌套字段投影直连转发）、支持 `Scope` 包装的 `.omit`/`.pick` 对象解包，确保只读内联调用直接读取原对象字段、零中间结构构造与拷贝。
    - 结合 `analysis/inline/selection/` 与 `analysis/state/borrowing/` 收紧大结构体与 `.omit`/`.pick` 只读非逃逸参数的 `*const` 借用与安全内联策略（不引入明显代码体积膨胀，服务 `AR-8` `Debug` 栈帧 `≤ 8 KB` 目标）。
    - 新增 `packages/test/tests/ownership/zc5_dx26_omit_pick_test.zig` 覆盖大结构 `.omit("heavy")` 只读传参零整包拷贝、`{ ...x.omit("a"), b }` 展开融合与逃逸返回保留值语义反例。

- [x] **Refinement Track 568-R1（`DX-26(2)` 精确 `containsBorrowed` 逃逸判定与 `zc5_dx26_ref_scope_test` 修复）**
    - **OWNS**: `packages/genz/src/analysis/aggregate/execute/scope_references.zx`, `packages/genz/src/analysis/aggregate/execute/contains_borrowed.zx`, `packages/test/tests/ownership/zc5_dx26_ref_scope_test.zig`
    - 将 `scope_references.zx` 过严的 `!placementStorageFree(...)` 守卫（误拒所有含切片/对象的纯值返回结构体如 `Output`/`Dispatch`）替换为精确的 `containsBorrowed(cache.types, cache.borrowed, result_type)` 不可变类型可达性判定（仅当返回类型本身或可达子类型含 `*const` 借用指针或保守不透明句柄时保留外层提升，纯值结构体/列表/可选/标签联合安全在分支块内收口 `state_reference_N`）。
    - 修复 `zc5_dx26_ref_scope_test.zig` 中过小 `score` 被嵌套 SROA 完全内联导致无 `state_reference_` 的问题（改用含 `loop` 的非内联 `score`），并补齐“返回含切片纯值结构体（非 `placementStorageFree` 且 `containsBorrowed == false`）的冷分支槽位成功块级收口”测试与逃逸反例测试。

- [x] **Refinement Track 568-R2（`DX-26(1)` 测试收口与非原地 1 未改字段 `var z_upd_` 消除）**
    - **OWNS**: `packages/genz/src/analysis/object_update/emit/resume_finish.rx`, `packages/test/tests/ownership/zc5_dx26_omit_pick_test.zig`
    - 在 `object_update/emit/resume_finish.rx` 当 `!in_place_candidate` 且 `unchanged_count <= 1`（含 `all_changed` 与 2 字段仅改 1 字段）时跳过拷贝打补丁 `var z_upd_`，直接落回字段字面量（保留 `in_place_candidate == true` 全字段原地直写路径），消除冗余栈 `var` 并恢复 `zc3_thread_update_test.zig:563` 零修改通过。
    - 修复 `zc5_dx26_omit_pick_test.zig` 误在顶层 `zx_shape_*` 元数据上搜索 `.heavy`/`.big_keep` 的断言范围（改为精确切片 `executeIn`/`executeState` 函数体校验），并补齐非内联函数消费 `.omit("heavy")` 测试。

- [x] **主控串行集成、验证与收口**：
    - 实测本批收口后 `packages/compiler` 顶层 `var state_reference_` 下降幅度，确认 `test-zc-zero-copy`（`Debug` & `ReleaseSafe`）全部通过；
    - 执行三阶段逐字节不动点构建、空闲隔离 3× `smoke_stage1.py`（`<= 12.0s / <= 1200 MB`）、`Batch A` 8/8、核心回归矩阵与 `unref == 0`；
    - 勾选 `docs/todos_self_hosted.md` `DX-26` `[x]`（经实测 `otool -tV`，`AR-8` `<= 8 KB` 调试栈帧目标还需后续针对多分支 `callThread` 局部临时槽位复用的专项推进，本批不提前勾选 `AR-8`），晋升 `w568-stage3`，写精简 `wave-568.md`，更新 `HANDOFF.md`，提交推送。
