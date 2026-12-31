# Plan 723 — Pure-ZX/RX Compiler & Toolchain Defect Closure (`DX-130`, `DX-109`, `DX-124`, `DX-129`, `DX-127`, `DX-108`, `DX-93` & Workspace `Deque` Zero-Copy)

> **对应清单条目**：[todos_self_hosted.md](../../todos_self_hosted.md) `DX-130`、`DX-109`、`DX-124`、`DX-129`、`DX-127`（`10:44` 巡检已同步定案入队）、`DX-108`、`DX-93`（以及 `next_directory.zx` 零拷贝优化与多层嵌套工作区测试；按 `AR-31` 与后续 `GS-3..4` 及删 Zig 自举迁移波严格分离，作为 `GS-3` 在 `packages/{compiler,genz}` 零内存膨胀、零吞值包装壳使用泛型函数与 `packages/kit` 的前置里程碑）
> **严格边界**：零改动生产 `.zig`（`PROD_ZIG == 0`）；零改动官网 `packages/website/`；并发轨道 `--owns` 100% 严格互斥，所有 worker 使用 `Model="Gemini Helium (XHigh)"` + `Workspace="inherit"`，动手前必读根目录 `SKILL.md`，禁止在 worker 内运行任何 `zig build` / `zxc build` / `zxc-bootstrap`。

---

## 共享辅助函数归属声明（`AR-31`）

- `packages/compiler/src/zx/modules/monomorphize/select_checks.zx`（单态化增量待检函数与传递调用者拓扑筛选）唯一归属 **Track A**
- `packages/core/src/integer/key_index.zx`（`writeKeyAt<K>`，`main.pkg.yaml` 泛型函数零 RSS 尖峰端到端实证）唯一归属 **Track A**
- `packages/compiler/src/zx/analysis/analyzer/expressions/operators/align_optional_eq.zx`（等值比较可空对齐辅助）唯一归属 **Track B**
- `packages/compiler/src/zx/ir/canonical/expressions/is_discardable_statement.zx`（`DX-127` 带 `mut` 实参原地调用语句丢弃单一事实源判定）唯一归属 **Track D1**

---

## 并发轨道与严格互斥 `--owns` 划分

### Track A — `DX-130` 单态化增量所有权/拷贝校验与调用重映射单次拷贝优化 + `main.pkg.yaml` 实证

- **`--owns`**：`packages/compiler/src/zx/modules/monomorphize/`、`packages/core/src/integer/`
- **待办任务**：
    - [x] 在 `packages/compiler/src/zx/modules/monomorphize/model.zx` 保持 `MonoOutput` 不变（零 `.zig` Facade 改动），新增 `export type CompactOutput = MonoOutput & { check_ids: u32[] }`
    - [x] 在 `packages/compiler/src/zx/modules/monomorphize/topo.zx` 对 `order` 使用 `Array.withCapacity(total)` + `appendAssumeCapacity` 预分配；在 `compact.zx` 对 `buildComplete` 列使用 `Array.withCapacity(order.length)` + `appendAssumeCapacity` 预分配，并将 `remapExprCalls` 中逐调用点 `copy(st.extra).with(...)` 修复为首改单次 `copy`、后续原地 `.with(...)`
    - [x] 新增 `packages/compiler/src/zx/modules/monomorphize/select_checks.zx` 并接入 `compact.zx`、`check_init.zx`、`run.rx`：仅收集新克隆的具体单态函数及其传递本地调用方（逆拓扑序压栈）
    - [x] 在 `packages/core/src/integer/key_index.zx` 恢复泛型函数 `writeKeyAt<K>` 并在 `integer/index/insert_columns.zx` 与 `integer/wide_index/insert.zx` 接入

### Track B — `DX-109` + `DX-124` 泛型双向比较/三元推导修复与 `DX-129` 多分支 `yield` 死 `$done` 分叉消除

- **`--owns`**：`packages/compiler/src/zx/analysis/analyzer/expressions/{hints,operators,traversal}/`、`packages/test/tests/generics/`、`packages/test/tests/generators/`
- **待办任务**：
    - [x] 修复 `hints/call.zx` 与 `traversal/imported/enter/enter.zx` 的 `resolveGenerics`，禁止把被调模板形参 `V`/`V?` 泄漏为外围期望类型
    - [x] 新增 `operators/align_optional_eq.zx` 接入 `operators/binary.zx` 补齐 `==`/`!=` 单侧 `Kind.Optional` 对称对齐；在 `traversal/{model,dispatch,binary,conditional}.zx` 支持无外围类型标注下 `cond ? null : genericOptFn(...)` 与 `null == genericOptFn(...)` 延迟回填
    - [x] 在 `traversal/generator/yield_finish.zx` 对无 `Take`/`TakeWhile` 的 `Reduce`/`Collect` 管线省略死 `!$gen_state.$done` `Conditional` 包装
    - [x] 在 `lg2_test.zig` 与 `fusion_test.zig` 补齐 `DX-109`/`DX-124`/`DX-129`（12 分支顺序 `yield` + `reduce`）回归测试

### Track C — `DX-108` 单文件生成器语义检查修复、`DX-93` 条件列表双括号折叠补齐与工作区 `Deque` 零拷贝优化

- **`--owns`**：`packages/compiler/src/zx/ir/canonical/validation/unit/`、`packages/lint/src/layout/`、`packages/compiler/tests/style/`、`packages/test/tests/semantic_lint/`、`packages/cli/src/package/workspace/collection/`、`packages/test/tests/package_manifest/`
- **待办任务**：
    - [x] 修复 `packages/compiler/src/zx/ir/canonical/validation/unit/type_only.zx`（`DX-108`）放行已过 `ports.zx` 范围校验的 `Seq` 声明模块并在 `options_test.ts` 补测试
    - [x] 修复 `packages/lint/src/layout/{const.zx,projection/condition.zx}`（`DX-93`）并在 `format_test.zig` 与 `options_test.ts` 补幂等测试
    - [x] 移除 `packages/cli/src/package/workspace/collection/next_directory.zx` 冗余 `copy(base)` 并在 `workspace_cases.ts` 新增 3 层多分支目录发现测试

### Track D1 & D2（`10:44` 巡检动态追加：趁本次 `stage0` 晋升一并收口已定案的 `DX-127`）

- **Track D1 `--owns`**：`packages/compiler/src/zx/ir/canonical/expressions/`、`packages/compiler/src/zx/analysis/analyzer/statements/`、`packages/compiler/src/zx/analysis/analyzer/expressions/traversal/scopes/`
    - [x] 新增共享单一事实源 `packages/compiler/src/zx/ir/canonical/expressions/is_discardable_statement.zx`（统一覆盖 `Iteration` 与携带 `ExpressionKind.MutRef` 实参的 `Call`，同时拦截 `Kind.Task`、`Kind.ErrorSet`、`Kind.Atomic`、`Kind.PageRegion` 与 `$Cursor#` `Cursor`，放行普通返回值与由 `genz` 自动 `dispose` 的 `owned ref`）
    - [x] 在 `analyzer/statements/evaluate.zx`、`analyzer/expressions/traversal/scopes/binding.zx` 与 `ir/canonical/expressions/rules/scope.zx` 统一复用 `isDiscardableStatement`（消除三份重复 `isDiscardedIteration`）
- **Track D2 `--owns`**：`packages/test/tests/ownership/`、`packages/test/tests/state/`
    - [x] 在 `packages/test/tests/ownership/mut_test.zig` 与 `mut_lowering_test.zig` 补齐带 `mut` 实参（含顶层语句、`loop` `next` 回调与 Scale A 转发）忽略非 `void` 普通返回值的正例运行验证，以及无 `mut` 纯函数调用、返回 `Atomic` / `Cursor` 与 `try mutFn(...)` 仍报错的负例测试
    - [x] 在 `packages/test/tests/state/scoped_ref_lifecycle_test.zig` 补齐带 `mut` 实参调用返回 `owned ref` 作为独立语句被忽略时自动触发 `dispose`（零泄漏）的回归测试
- **集成期 `DX-107` + `DX-130` 彻底清零最后 `+56 MB` Facade 整表深拷贝与 `entry.zig` 增量校验（含 `11:05` 巡检建议）**：
    - [x] 在 `monomorphize/{model.zx,compact.zx,run.rx}` 透传 `order: u32[]` 并在 `packages/compiler/src/zx/modules/monomorphize.zig` 对全部未克隆既有函数（`old_id < orig.count()`）原位零拷贝复用已有 `files`/`symbols`/`control`/`stores`/`external`（仅在调用重映射发生时拷贝 `.extra` `u32[]`），仅对新增单态克隆函数调用 `packages/core/src/function_table/storage.zig` 权威 `ir.FunctionStorage.copy*` 辅助，物理删除 `monomorphize.zig` 中重复复制的 `copyStrings`/`copySymbols`/`copyExpressions`/`copyControl`/`copyContracts`/`copyStores`（净删生产 `.zig`，同步收口 `[x] DX-107`）
    - [x] 将 `select_checks.zx` 改为沿拓扑序单遍前向传播（仅在检测到 `callee > fid` 回边时回退多轮不动点），并在 `monomorphize.zig:runPureZx` + `project/execution/entry.zig` 返回 `changed` 与 `unchanged_prefix`：未发生单态化变更时跳过重复 `ownership/check.zig` 与 `Validate.validateProjectPrefix`，发生变更时保留已校验的 `prev_types`、`native = true` 与未改动函数前缀 `unchanged_prefix`（消除 `project.verified = .{}` 全量清零重检）
- **集成期 `DX-127` 循环体与块作用域匿名丢弃语句 `owned ref` 即时释放补齐**：
    - [x] 修复 `packages/genz/src/analysis/scope/bindings/{next,publish_binding,prepare_bindings}.zx`、`owned_ref/after_binding.zx` 与 `statements/emit/discard_plan.zx`（并推进代码生成指纹 `packages/compiler/src/backends/zig/fingerprint/const.zx` `v139 -> v140`）：匿名丢弃语句（`symbol.is_null`）持有 `owned ref` 时读取表达式自身类型（而非外围块结果类型 `request.type_id`）、退出 `iteration` 批处理快路径并在语句末尾即时发出 `dispose`（`defer_mode: null`）；同步修正 `mut_test.zig` 独立 `try` 语法错误码断言与 `scoped_ref_lifecycle_test.zig` 压缩变量名后顶层+条件块+循环三处 `closeStream` 断言
- **新 `stage0` 晋升后收尾**：
    - [x] 删除 `packages/cli/src/cli/build/lru/manifest.zx` 中的 `touchDigest` 吞值包装壳，直接写 `put(mut s.cache, entry, true, 0)` / `put(mut final_cache, input.active_digest, true, 0)` 并复验 `cli` 构建与单测

---

## 主控串行集成、三阶段不动点晋升与验收清单

- [x] 终止全部已完成子代理会话，核验 `zxc format --check` 与 `zxc lint --no-comments` 覆盖全部变更 `.zx`/`.rx` 文件零诊断
- [x] 经 `scripts/run_bounded.py` 串行构建根 `zig build` 与单分区 `ReleaseSmall` `packages/compiler` `zig build bootstrap-stage -j1 -Doptimize=ReleaseSmall -Dgenerated-partitions=0`，跑通 `packages/compiler` `zig build test`（含 `format_test.zig`）、`test-lg1`、`test-lg2`、`test-generators`、`test-generators-cursor`、`test-mut`、`test-state`、`test-kit-pilot`、`options_test.ts`、`workspace_test.ts` 及 `zxc lint --semantic --no-comments packages/kit/src/lru/iter_mru.zx`
- [x] 空载隔离运行 `scripts/smoke_stage1.py` 验证在 `main.pkg.yaml` 已实例化 `writeKeyAt<K>` 的真实场景下峰值 RSS 稳定在 `~288 MB` 量级且耗时无爬坡；清缓存执行三阶段自编译不动点（`stage1 -> stage2 -> stage3`，验证 `stage2 == stage3` SHA-256 逐字节一致 `867875ad71a4bc84295dae8ab4615d933d9afc53494270aa019370f82bba7233`）并晋升新 `stage0`（同步登记 `.zig-cache/.cleanup-keep`），随后移除 `manifest.zx` `touchDigest` 吞值壳并重编 `zxc`
- [x] 验证 7 清单 `--report-unreferenced --workspace --fail-on-findings`（`unref == 0`）、`check_repo_rules.py`（`REPO_RULES=PASS`）与 `audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS`）
- [x] 勾选 `[x] DX-93`、`[x] DX-107`、`[x] DX-108`、`[x] DX-109`、`[x] DX-124`、`[x] DX-127`、`[x] DX-129`、`[x] DX-130`，归档 `wave-723.md`，刷新 `HANDOFF.md`（指向新 `stage0`），全量提交并推送 `origin/master`
