# Wave 383: 多 Root 并行不交集写入校验与 TX 分阶段 touched 修复

**结论**：打通 `<Parallel>` 分支（`<Call>` / `<Dispatch>` / `<Task>` + `<Provider state={...}/>`）并发写入互不相交 `configureState` Root 的编译器与运行时闭环，并修复多 Root TX 分阶段 Staging 缺失 `.touched` 的存量生成缺陷；完成 `S2-多Root` 勾选与全量 `Tier 1 12/12 PASS`。

- **Smoke**: `bin=12.75 MB`, `wall=8.50s`（Tier 1 复测 `8.06s`）, `max_rss=275MB`
- **Verify**: `Tier 1 PASS`（12/12, `404.4s`），`test-state` `74/74 PASS`，`runtime_e2e_test.ts` `17/17 PASS`，`ZXC_CHECK_OWNERSHIP=1` 四包 `total=0`

## 核心改动

- **并发 Root 白名单与纯净校验**（`parallel_ok.zx` 替代 `readonly.zx`、`program_purity.zx`、`analyze.zx`、`conditional.rx`、`scopes/prepare.rx`、`parallel_task/*.rx`）：开启 `allow_state_writes` 时仅放行显式 `$store.@root(...)` 状态写入，保持隐式单一 Root、遗留 `<Store>` 与事务原语在 `<Parallel>` 中继续受禁。
- **不交集冲突与事务守卫**（`check_parallel_roots.zx`、`execution_facade/*`、`flow_compile.zig`、`flow.zig`、`validate.zig`、`frontend.zig`）：新增 `RxCheckParallelRoots` 拒绝同 Root 读写/写写冲突及 `<Transaction>` 内（含跨模块 `<Call>` 传递调用）可写 `<Parallel>`。
- **多 Root TX `TxOp.touched` 补齐**（`tx_stage.zx`、`tx_stage_slots.zx`、`tx_stage_touched.zx`、`tx_stage_op.zx`）：为 `stageInTransaction` 补齐 `zx_touched: [ROOT_COUNT]bool` 标记与 `TxOp.touched` 字段构造，修复多 Root 下通过 ZX 状态函数写库导致的 `zxc_state` 编译缺字段错误。
- **测试与任务清单**（`multi_root_test.zig`、`runtime_e2e_test.ts`、`todos_self_hosted.md`）：新增 5 组正/负向编译单测与 `S2-multi-root-b2` 并发提交端到端测试并勾选 `[x] S2-多Root`。
- **Diff**：`packages/compiler` 4 个生产 `.zig` 净增 `+70L`（`flow_compile.zig +36`, `flow.zig +28`, `validate.zig +5`, `frontend.zig +1`, `MAX_SINGLE=+36`）；其余改动均位于 RX/ZX、测试与文档。
