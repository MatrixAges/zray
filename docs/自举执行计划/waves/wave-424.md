# Wave 424 (`S4b-1`: Positional Local `useState` & `useReducer` with Bounded Map-LRU)

**结论**：完成 `S4b-1`——在不声明 `<State>` 的前提下实现函数位置隔离的 `useState(initial)`、`useReducer(reducer, initial)` 与有界容量 `{ key, capacity }` Map-LRU 局部状态切片，打通结构化 AST 降级、纯初始化提取、`<Call fn>`/`<Call module>` 调用点特化与 `<Transaction>` 原子回滚，并修复对象/联合体类型构造悬垂名与多模块特化泄漏。

- **Stage1 & Verify**：`w424-stage1`（`-Doptimize=ReleaseSmall`）`BIN=13,045,856 B`（`12.44 MB` <= `13,631,488 B`），`Segment __TEXT=12,839,187 B`；`smoke_stage1.py` `wall=9.53s max_rss=283MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；`test-state` `99/99`（0 泄漏）、`test-state-runtime` `25/25`（含 10k-key 有界 LRU 与 `<Transaction>` 回滚 E2E）、`test-rx-state-app` `8/8`、`test:rules` `44/44`；`TIER1_VERIFY=PASS (12/12, 203.4s)`、`format:check` `exit=0`、`REPO_RULES=PASS`、`AUDIT=PASS (unref_repo=0f/0e)`。

## 核心改动

1. **局部状态抽取、AST 降级与 `lru_ir` 结构化生成（`packages/compiler/src/rx/analysis/state_hooks/`）**：在 `extract_local_state.zx` / `extract_use_state.zx` / `extract_use_reducer.zx` 校验顶层调用、解构绑定、setter/dispatcher 不逃逸与参数契约，在 `ast_lower/`（含条件可选类型注解、MRU 更新与有界淘汰）与 `lru_ir/`（结构化 IR 构建及 `sliceOrder` 复用）生成 `$store.$hooks/` 状态读写与容量淘汰逻辑。
2. **纯初始化编译、调用点特化与事务补全（`packages/compiler/src/rx/analysis/project/mixed/`）**：新增 `local_states.zig` 编译局部初始值与 LRU upsert IR 并校验可哈希键与禁存类型（`void`/ref/capability）；扩展 `local_ref_sites.zig` / `state_hooks.zig` / `state.zig` 特化 `$store.$hooks/` 切片并消除 `BufferFirstAllocator` 溢出与悬垂控制流指针；在 `zx.zig` 为纯局部状态 `<Transaction>` 补齐 `__zx_tx_begin`/`__zx_tx_commit` 事务绑定。
3. **类型构造生命周期修复与全链路测试（`packages/compiler/src/zx/analysis/semantic/constructing/`、`packages/test/tests/state/`）**：修复 `row.zx` / `publication.zx` 中 `Object` 与 `TaggedUnion` 字段名使用已释放临时 arena 指针导致的 `unknown object field`；在 `local_state_hooks_test.zig` 新增无键/有键、跨 `<Call fn>`/`<Call module>` 隔离及 9 类负例编译诊断并在 `runtime_e2e_test.ts` 补齐 10k-key 有界 LRU 淘汰与事务回滚 E2E 校验。

- **Diff**：`PROD_ZIG +608 -43 NET=+565 (SEED_NET=+0)`，`EFF_RX_ZX +1809 (eff +2192/-383, raw +3132/-496 net +2636, new_files=17, unref_repo=0f/0e)`。
