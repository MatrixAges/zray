# Plan 724 — `GS-3`: `packages/{compiler,genz}` Deduplicating Interners, Hand-Rolled Table/Loop Absorption & `478` `0..3`-Param Unpack Shell Simplifications

> **对应清单条目**：[todos_self_hosted.md](../../todos_self_hosted.md) `GS-3`（前置 `GS-2` `[x]` 与 `DX-130`/`DX-127` + `w723-stage3` `stage0` `48827099e` 已合入 `origin/master`）
> **严格边界**：零改动生产 `.zig`（`PROD_ZIG == 0`）；零改动官网 `packages/website/`；与删 Zig 自举迁移波严格分离；严守 [zx_codebase_generic_simplification_plan.md](../../zx_codebase_generic_simplification_plan.md) §3“三不改”禁区；3 轨 `--owns` 100% 严格互斥，所有 worker 使用 `Model="Gemini Helium (XHigh)"` + `Workspace="inherit"`（动手前必读根目录 `SKILL.md`，禁止运行任何 `zig build` / `zxc build` / `zxc-bootstrap`，大轨道分两批通过 `send_message` 复用上下文逐步推进）。

---

## 共享辅助函数归属声明（`AR-31`）

- `packages/core/src/interner/{model,empty,intern,dedup,all_unique,index}.zx`（极简泛型去重驻留器 `Interner<T>`、`empty<T>()`、`intern<T>(mut table, item)`、保插入序去重 `dedup<T>(items)` 与全异判定 `allUnique<T>(items)`）唯一归属 **Track A**

---

## 并发轨道与严格互斥 `--owns` 划分

### Track A — 共享泛型驻留器 `core/interner`、`packages/compiler/src/zx/` 去重/扩容收敛与 `69` 个 `0..3` 参叶拆包壳清理

- **`--owns`**：`packages/core/src/interner/`、`packages/compiler/src/zx/`
- **待办任务**：
    - [x] 新建 `packages/core/src/interner/{model,empty,intern,dedup,all_unique,index}.zx`：基于单块列式 `Map<T, u32>` 与 `Set<T>` 提供零开销泛型 `Interner<T>`、`empty`、`intern`、`dedup`（复用 `Set.values` 保序视图）与 `allUnique`
    - [x] 将 `packages/compiler/src/zx/modules/compiled/validation/{unique_column.zx,exports/members.zx}` 切换至 `core/interner` `allUnique` 并**物理 `git rm` `packages/compiler/src/zx/modules/compiled/validation/unique.zx`**；将 `packages/compiler/src/zx/ir/canonical/native/bindings/bindings_unique.zx` 三重循环（`O(N*M^2)`）简化为 `allUnique`（`O(N*M)`），将 `declarations/imports_unique.zx` 双重循环（`O(N^2)`）升级为 `Set<[string, string]>`（`O(N)`）
    - [x] 将 `packages/compiler/src/zx/` 全部 **14 处**从零分配的手写 `.push(0|false|null|...)` 初始化循环（`analyzer/expressions/objects/order.zx`、`semantic/normalizing/normalize_recursive.zx`、`semantic/querying/contains.zx`、`semantic/resolving/{has_value_cycle,recursive_decl}.zx`、`semantic/types/validation/hashable_key.zx`、`ir/canonical/validation/external/has_borrowed_native.zx`、`modules/compiled/initializer_registry/rebuild.zx`、`modules/compiled/validation/exports/name_index.zx`、`modules/native/signatures/has_unowned_ref.zx`、`modules/semantic_cache/restoring/rebind/reserve.zx`、`modules/source_index/{rebuild,unique}.zx`、`ownership/loops/activations/push.zx`）收敛为单次分配 `Array.filled`（增量已有缓冲区追尾扩展 `mark_mut.zx`、`pattern/pad.zx`、`resolving/object.zx` 保留原地几何扩容 `.push`，严禁 `copy(...).concat(...)` 破坏独占原地扩容）
    - [x] 将 `packages/compiler/src/zx/` 内已静态排除全部外部 `Input`/`Output` 类型引用、FFI 入口与 `Context` 参数的 **69 个** `0..3` 参元组/零参叶拆包壳简化为具名直接参数 `export default function`

### Track B — `packages/compiler/src/{rx,backends,inputs,library,verification,hardware}/` 容器/驻留表收编、冗余微文件删除与 `201` 个 `0..3` 参叶拆包壳清理

- **`--owns`**：`packages/compiler/src/{rx,backends,inputs,library,verification,hardware}/`
- **待办任务**：
    - [x] 将 `rx/analysis/project/source_graph/{construct/register.zx,sort.zx}` 与 `references/index/publish.zx` 中的 `zeroes(n)` 统一替换为 `Array.filled(n, 0)`，移除 `source_graph/index.zx` 再导出并**物理 `git rm` `packages/compiler/src/rx/analysis/project/source_graph/zeroes.zx`**；将 `backends/zig/signature_plan/{enqueue_imports,enqueue_column}.zx` 收拢为 `select.zx` 内单一无二次查表 `addImports` / `enqueueColumn` 私有辅助并**物理 `git rm` `enqueue_imports.zx` 与 `enqueue_column.zx`**；同步更新 `backends/zig/fingerprint/const.zx`（`v141`）
    - [x] 将 `backends/zig/output/type_shards/render/dedup_imports.zx` `pass1` 的 `O(N^2)` 线性扫描收编至 `core/interner` `Interner<ImportGroupKey>`（`O(N)`）；将 `backends/zig/source_abi/unique.zx` 的 `O(N^2)` 双重循环升级为 `Map<string, { identity: string, conflict: bool }>`（`O(N)`）；在 `rx/analysis/state_hooks/ast_lower/{model,intern,build_listener_ast,lower_ast}.zx` 为 `AtomPool` 增加 `<= 32` 项零 `Map` 拷贝快路径与 `>= 32` 项惰性 `atom_offsets: Map<string, u64>` `O(1)` 索引（全子系统 53 文件 `mut buf: AstBuf` 化登记至 `DX-132`）
    - [x] 将归属域其余 **15 处**从零分配的手写 `.push(...)` 初始化循环（`backends/zig/{output/type_shards/{buckets.zx,scope/group.zx},partition/demand/group.zx,store_initializers/index_slots.zx}`、`rx/analysis/inference/{assignment/{application/deferred.zx,classes/{join,representatives}.zx,registration/rebuild.zx},watchlist/seed.zx}`、`rx/analysis/project/{input_defaults/mark.zx,prepare/flow/open.zx}`、`rx/schema/tree/validate/bind_attributes.zx`、`rx/syntax/document/{links,slots}.zx`、`verification/graph/commit.zx`）收敛为单次分配 `Array.filled`（增量已有缓冲区追尾扩展 `expr/post_spans.zx`、`graph/{sync_spans,watch_upd}.zx`、`unification/occurs/contains.zx` 保留原地几何扩容 `.push`，防止 `03d_solver` `O(N^2)` 拷贝膨胀）
    - [x] 分两批（`100` + `101`，经 `send_message` 复用同一子代理会话）将归属域内已排除全部外部类型引用的 **201 个** `0..3` 参元组/零参叶拆包壳简化为具名直接参数 `export default function`

### Track C — `packages/genz/src/` 手写哈希去重收编、`Array.filled` 收敛与 `208` 个 `0..3` 参叶拆包壳清理

- **`--owns`**：`packages/genz/src/`
- **待办任务**：
    - [x] 将 `packages/genz/src/analysis/abi/names/build.rx` 直接切换为 `<Call fn="core/interner.dedup" />`（`<Return value={$ctx.dedup} />`），并**物理 `git rm` `packages/genz/src/analysis/abi/names/unique.zx` 与 `packages/genz/src/analysis/abi/names/probe.zx`**（净删 2 个文件 / 86 行手写线性探测哈希表）
    - [x] 将 `packages/genz/src/` 其余 **17 处**手写 `.push(...)` 扩容初始化循环（`iteration/buffers/graph.zx`、`loop_copy/{control_bindings,expr_mask}.zx`、`object_update/emit/boxed_values.zx`、`references/{roots,thread}.zx`、`selection/labels/{grow,initialize}.zx`、`state/unboxed.zx`、`string_append/{analyze_loop,validate_accesses}.zx`、`types/{definitions/construct/initial.zx,reachability/grow.zx,shared/index_entries.zx,state/construct/initial.zx}`、`uniqueness/{function/summary/empty_output.zx,group/ends.zx}`）收敛为单次分配 `Array.filled`
    - [x] 分两批（`104` + `104`，经 `send_message` 复用同一子代理会话）将 `packages/genz/src/` 内已排除全部外部类型引用的 **208 个** `0..3` 参元组叶拆包壳简化为具名直接参数 `export default function`
    - [x] 补齐 `functions/body/execute/driver/{field_borrow_chain,field_borrow_symbols}.zx` 与 `scope/bindings/alias_candidate.zx` 在 `state_active` 下对未选中（`!selected` ABI 直通）聚合体、空 `Scope` 剥壳及直接 `const` 指针别名的 `borrowed_symbols` 透传，修复 `test-cz1` `KIT-6Q` 单测退化

---

## 主控串行集成与验收清单

- [x] 终止全部已完成子代理会话，核验 `zxc format --check` 与 `zxc lint --no-comments` 覆盖本次全部变更/新增 `.zx`/`.rx` 文件零诊断
- [x] 经 `scripts/run_bounded.py` 串行重编根 `zig build` 与单分区 `ReleaseSmall` `packages/compiler` `zig build bootstrap-stage -j1 -Doptimize=ReleaseSmall -Dgenerated-partitions=0`，跑通 `packages/compiler` `zig build test`、`packages/cli` `zig build test` 及定向回归套件（`test-cz1`、`test-mut`、`test-state`、`test-lg2`、`test-generators`、`test-ownership-contracts`）
- [x] 空载隔离运行 `scripts/smoke_stage1.py`（验证墙钟、峰值 RSS 与 `zxc-bootstrap` 二进制体积无退化），并清缓存执行三阶段自编译不动点（`stage2 == stage3` SHA-256 逐字节一致）
- [x] 验证 7 清单 `--report-unreferenced --workspace --fail-on-findings`（`unref == 0`）、`check_repo_rules.py --base HEAD --check-serve`（`REPO_RULES=PASS`）与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`，`PROD_ZIG == 0`）
- [x] 勾选 `[x] GS-3`，归档 `wave-724.md`，刷新 `HANDOFF.md`，全量提交并推送 `origin/master`
