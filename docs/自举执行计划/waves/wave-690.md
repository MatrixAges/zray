# Wave 690 — 自闭合 `<Provider ... />` 块尾清理、`owned ref` 移交修复与 `[x] SR-3` `stage0` 晋升

- **结论**：按 [plan-690.md](../plans/plan-690.md) 统一自闭合 `<Provider ... />`（覆盖 `capability`/`context`/`state`/`ref`）块尾及 `<If>` 内 `<Else>` 前逆序 `ProviderExit` 降低，修复 `genz` 未使用 `owned ref` 移交绑定被提前跳过导致 `var __zx_ref_live_*` 未变编译报错的缺陷，并完成单分区 `ReleaseSmall` 三阶段冷自编译逐字节一致晋升（`[x] SR-3`）。
- **Metrics**：`w690-stage2==w690-stage3=PASS (16,329,296 B / 15.57 MiB, -Doptimize=ReleaseSmall -Dgenerated-partitions=0, sha256=334895dc…)` | `3x idle smoke_stage1=11.64s/266MB, 11.58s/266MB, 11.65s/265MB (vs w689 -12MB/-4.4%, ast_check=PASS, STAGE1_SMOKE=PASS)` | `zxc(ReleaseFast)=32,825,760 B` | `packages/compiler test=PASS` | `test-state-runtime=37/37 (incl. SR-1/2/2b/3)` | `test-state(Osafe+Debug)=149/149` | `test-rx-inference(Osafe+Debug)/text/formatting(82/82)/bt9(4/4)=PASS`
- **核心改动**：
    - `packages/compiler/src/rx/analysis/project/prepare/flow/tx_rewrite.zx`：移除 `hasRewriteScope` 对 `Provider` 子节点非空限制，在 `flattenChildren` 维护 `pending_exits` 并在块尾及 `<Else>` 之前按 LIFO 顺序补发 `ProviderExit`。
    - `packages/genz/src/analysis/{statements/emit,scope/bindings}/`：`skip_binding.zx` 与 `next.zx` 在 `owned_ref_active` 时禁止跳过未使用 `owned ref` 移交绑定（保留 `data.borrowed` 跳过避免同名遮蔽），同步更新 `constant.rx`、`collect_binding.rx`、`iteration_binding.rx`。
    - `packages/test/tests/{state/scoped_ref_lifecycle_test.zig,state/runtime_e2e_test.ts,formatting/rx/cases.ts}`：补充 `SR-2b` 自闭合 `<Provider ref>` 编译/作用域/拒例/格式化/运行时 E2E（0B 全局状态）及 `SR-3` Debug 档 25 轮压测与 `FailingAllocator` OOM 零泄漏扫描。
    - 规范同步：更新 `AGENTS.md` 内置子代理为 `Gemini Helium (XHigh)` 并记录两条用户新需求至 `docs/user_request.log`。
- **Diff 摘要**：自闭合 `<Provider ... />` 清理、未使用 `owned ref` 移交守卫修复与 `[x] SR-3` 新 `stage0` 晋升已全部落地；下一步推进 `SR-4`（`redundant-manual-ref-dispose-try` 提示与仓内文档同步，不含官网）。
