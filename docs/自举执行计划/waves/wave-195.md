# Wave 195 收口记录（Tier 1 · `Stage 4B` / `S4-B1` Part 1 Pilot：内置不可变 `Map<K, V>` 与 `Set<K>` 类型、核心操作与结构化代码生成）

> 基线：`35b915bd9`（Wave 194 / `Stage 4A`）· 固定 `stage0`：`.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap` · **完成 `S4-B1` Part 1 端到端试点（`S4-B1` 在 `docs/todos_diagnosis.md` 保持 `[ ]`，由 Wave 196 收口全量特性）** · 零新增四类越界、零 `RawCode`、零 `@ptrCast`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波代码与文档改动

1. **`packages/core`（IR / `TypeTable` / 指纹 / 异常效应，`ir_version = 39`）**：
    - `type_table/{const,model,kind,code,retained}.zx`、`root.zig`、`storage.zig`：新增 `kind_map = 10`（`Kind.Map`）与 `kind_set = 11`（`Kind.Set`）及精确枚举分发（消除通配回落误判）。
    - `interfaces/memory/function_descriptors.d.zx`、`ir.zig`、`expression_table/`、`ir/fingerprint/`、`error_effects/expression/intrinsic.zx`：新增 `ExpressionKind.Map`、`SequenceKind.Map`、`MapEntries`、7 个集合操作码 `CollectionKind.{MapGet, MapHas, MapSet, MapDelete, SetAdd, SetHas, SetDelete}`（读操作与空构造零异常效应，写操作返回 `OutOfMemory`）；升级 `ir_version = 39`。
2. **`packages/compiler` + `packages/lint`（多参泛型解析、语义哈希键校验、Analyzer、IR、Ownership、RX、Verification 与 Backends）**：
    - `frontend/parser/{types/application_end.zx, syntax/native/types.zx}`、`core/src/ast.zig`、`analysis/types/resolve.zig`、`packages/lint/src/syntax/type_shape.zx`：支持双参数泛型 `Map<K, V>` 与单参数 `Set<K>` 解析与 lint 形态校验。
    - `zx/analysis/semantic/` & `modules/`：新增 `hashable_key.zx` 确定性可哈希键约束（放行非浮点整数/`bool`/`string`/`u8[]`/无载荷 `enum`/递归 `Tuple`/`Object`，拒绝 `f32`/`f64`/切片（`u8[]` 除外）/`Map`/`Set`/`Task`/`Optional`/`TaggedUnion`）与 arity/container/缓存/依赖分发更新。
    - `zx/analysis/analyzer/`、`zx/ir/`、`zx/ownership/`、`rx/analysis/`、`verification/`、`backends/zig/fingerprint/`：支持 `Map.empty()` / `Set.empty()` 上下文推导、`.size`（`ExpressionKind.Length` -> `u64`）与 7 个集合方法调用、规范 IR 校验、借用与别名传播及指纹生成；同步在 [packages/napi/src/declarations.zig](../../../packages/napi/src/declarations.zig) 标记 `.map`/`.set` 为暂不支持的 N-API 边界类型。
3. **`packages/genz`（`ZxMap(K, V)` / `ZxSet(K)` 统一平坦降低与全 AST 结构化发射）**：
    - `packages/genz/src/analysis/`（含 `types/{abi,shared,definitions,state,layout}`, `uniqueness/`, `state/`, `capability/`, `host/`, `iteration/`, `store/epoch/`）：将 `Kind.Map(K, V)` 降低为 `ZxMap(K, V)`、`Kind.Set(K)` 降低为 `ZxSet(K)`，并过滤 `uniqueness/` 对 0 槽位 `Map`/`Set` 的列表 `buffer_slot` 查询，避免借用循环 panic。
    - 新增 [map_runtime.zig](../../../packages/genz/src/zx/map_runtime.zig) 并在 [types.zig](../../../packages/genz/src/zx/types.zig)（严格按 `programHasMaps(program)` 门控发射）、[evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig)、[lower.zig](../../../packages/genz/src/zx/lower.zig)、[loop_copy.zig](../../../packages/genz/src/zx/loop_copy.zig)、[string_append.zig](../../../packages/genz/src/zx/string_append.zig) 集成：全 `node.Storage` 结构化 AST 发射 Swiss-table `ctrl` H2 + 紧凑 `entries` 确定性插入序存储与无墓碑后移删除，`exclusive = false` 安全 COW，支持 `u8..u64`/`i8..i64`/`bool`/`[]const u8`/`enum`/`struct`（Zig 0.17.1 `@typeInfo(T).@"struct".field_names`）与 `errorName`。
4. **测试收口**：
    - 新增 [s4b1_map_set_test.zig](../../../packages/test/tests/collections/s4b1_map_set_test.zig) 并在 [packages/test/build.zig](../../../packages/test/build.zig) 注册独立运行的 `test-map-set`（5 项测试：CRUD、COW 快照隔离与 `programHasMaps` 门控、复合键 + 1,000 项扩容/删除、`Set<string>`/`Set<u64>`、9 项负向编译诊断）。

## 2. 验证与实测结果

1. **`w195-stage1` 冒烟红线**：
    - `packages/compiler` `zig build bootstrap-stage -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w192-stage2` — **PASS**；
    - `python3 scripts/smoke_stage1.py --bin .zig-cache/verification-tmp/w195-stage1/bin/zxc-bootstrap` — **`wall=6.00s max_rss=239MB bin=11.99MB`**，`STAGE1_SMOKE=PASS`（远低于 `<=1200MB / <=12s / <=13MB` 红线，零 RSS 回退）。
2. **`test-map-set`（5/5 真实编译与 Zig 运行期执行）**：
    - `packages/test` `zig build -j2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w192-stage2 test-map-set --summary all` — **`5/5 tests passed`**（`MaxRSS: 262M`）。
3. **编译器与 CLI 全套回归**：
    - `packages/compiler`: `zig build test`（`380/380 tests passed`：`39` + `320 zx-frontend` + `21 zx-integration`）与 `zig build test-rx -Dgenerated-partitions=0`（`39/39 tests passed`）— **PASS**；
    - `packages/cli`: `zig build`（`69/69 steps succeeded`）与 `zig build test`（`35/35 tests passed`：`31 zx-runtime` + `4 zx-store`）— **PASS**。
4. **合规门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve` — **`AUDIT=PASS`**；
    - `check_repo_rules.py --files --base HEAD --check-serve` — **`REPO_RULES=PASS`**。
