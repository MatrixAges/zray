# Wave 170 收口记录（Tier 1 · 纯诊断新特性波 · `Stage 4A` `S4-A1` 受切片保护的名义递归数据类型）

> 基线：`f3e4478c8`（Wave 169 / `S2-C2b`）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新增手写生产 Zig（`PROD_ZIG +0 -0 NET=+0`）、零 `worktree`、零 `mutable_opaque` 新增。

## 1. 本波完成内容（`Stage 4A` `S4-A1`）

1. **IR 校验与值周期安全性（`packages/compiler/src/zx/analysis/semantic/types/validation/`）**：
    - `children.zx` 允许 `Kind.Object` / `Kind.TaggedUnion` 引用表内已预留或前向节点（`child < table.kinds.length && child_kind != Kind.ErrorSet`），同时严格保留 `Kind.Tuple` 的 `child < owner` 不变式（既有 `references_test.zig` 零修改全绿）。
    - 新增 `value_cycles.zx` 并在 `validate_types.rx` 接入零分配无环快路径 + 迭代三色 DFS 值周期校验：沿着按值内联边（`Optional`、`Tuple`、`Object`、跳过占位 `0` 的 `TaggedUnion`）检测无限大小直环并拦截，放行经 `List(T)`（切片）截断的自指与互递归代数数据类型。
2. **两阶段名义类型预注册与前置声明解析（`packages/compiler/src/zx/analysis/semantic/resolving/`）**：
    - 新增 `recursive_decl.zx`、`shell_reserve.zx`、`shell_commit.zx`、`has_value_cycle.zx`、`open_declaration.zx`，配合 `model.zx`、`frame.zx`、`initial.zx`、`name.zx`、`tagged_union.zx`、`finish.zx`、`cache.zx` 实现两阶段名义壳预注册（`TaggedUnion` 与自/互递归 `Object` 先占位预留 `TypeId`，体解析完后按 `insert_offset` 拼接字段并平移后续行 `first` 偏移）；按需校验值周期（`"recursive type has infinite size"`），保持无名义别名自环原有诊断 `"recursive type aliases are not supported"`。
3. **跨模块提取、归并、规范化与查询闭环（`packages/compiler/src/zx/`）**：
    - `extracting/planning/visit.zx` 增设 `on_stack` 守护与前向 `Object`/`TaggedUnion` 预分配序号，保证 `List`/`Optional` 仍满足 `child < owner`。
    - `types/nominal/find_identity.zx`、`merging/`（新增 `row_has_forward.zx`、`has_forward.zx`、`bisimulate_nominal.zx`、`bisimulate_object.zx`、`match_recursive_object.zx`、`append_shell.zx`、`append_step.zx`、`backfill_recursive.zx`、`append_recursive.zx` 与 `append.zx`）、`normalizing/`（`step_acyclic.zx`、`normalize_recursive.zx`、`normalize.zx`）、`querying/contains.zx` 及 `modules/artifact/roots/closure.zx` 均配备无环快路径与前向安全/互模拟回填处理。
4. **`genz` 分析与代码生成前向闭环（`packages/genz/src/analysis/`）**：
    - 为 `types/layout.zx`、`types/state/plan.zx`、`state/{records,has_list,row_storage,small_value_table,material,keys}.zx`、`state/borrowing/{select_fixpoint,select}.zx`、`state/queries/build.zx`、`names/{fields,types}.zx`、`shape/walk.zx` 与 `construction/prepare/contains_retained.zx` 补齐无环 `has_forward` 快路径及有限轮次不动点/两趟规范化与三色环路访问守护。
5. **回归与端到端可执行测试（`packages/test/`）**：
    - 新增 `packages/test/tests/ir/s4a1_recursive_types_test.zig`（接入 `test-type-validation`，覆盖零分配 IR 校验、无限值周期拒收、逆序 `JsonEntry`/`JsonValue`/`Tree`/互递归多模块归并、standalone `emit` + `emitBundle` + library 往返）。
    - 新增 `packages/test/build/recursive_types.zig` 与 `packages/test/tests/language/types/recursive/{compile.zig,execution_test.zig,fixtures/{types,eval_json,sum_tree,sum_mutual,main}.zx}`（接入 `test-recursive-types`，覆盖源码与库模式构建运行）。

## 2. 验证、性能与门禁结果

- **`stage1` 增量构建与 `smoke_stage1.py`**：
    - `stage1`：`wall = 7.52s`，`max_rss = 546 MB`，`bin = 12.50 MB` — **`STAGE1_SMOKE=PASS`**（全部稳压于默认红线 `<= 1200 MB / <= 12s / <= 13 MB` 内）。
- **Tier 1 测试矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `packages/compiler`: `zig build test` — PASS。
    - `packages/test`: `test-type-validation`、`test-recursive-types`、`test-tagged-union`（含 standalone `compiler.zig.emit` + bundle + library）、`test-type-merge`、`test-contracts`、`test-midend-opt`、`test-semantic-cache`、`test-persistent-cache`、`test-library-link`、`test-arena`、`test-verification`、`test-rx-runtime`（`-j2`）— 全部 PASS。
    - `zxc lint` 检查全部触及 `.zx`/`.rx` 文件 — exit 0。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +0 -0 NET=+0`，`SEED_NET=+0`，`EFF_RX_ZX=+2158` / `eff +2482/-324` / `new_files=20` / `unref=0` / `micro_wrap=0`，`ptrCast=+0`，`bad_mem=0`，`zig_imp=0`，`std_opaque=0`，`extra_wt=0`，`serve_procs=0`，`zig_procs=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**；工作区零 `[PROBE]` 残留。
