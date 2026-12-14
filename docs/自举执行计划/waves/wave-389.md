# Wave 389: S3b-2a 应用级 `useRef` 降级、`sync` 原生并发放行与 `<Parallel>` 安全校验

**结论**：完成应用级 `useRef(refDef)` 解析/校验/降级（`dispose` 自动推导缺失 `<T>`、`ref_sync.rx` 解析 `.d.zx` 的 `sync` 字段、仅 `sync: true` `ref` 原生函数允许 `concurrent` 并放行 `<Parallel>`、`$ref.` 槽位与 `<State>` 能力边界、`useRef` 规则拦截），并通过 `test-state`（82/82）、`test-state-runtime`（17/17）、`test-native-declarations`、4 清单 `ownership` 与 `Tier 1 12/12` 验证；同步合入工作区中“方案 A：无状态环境能力改由 Effect Module 直调”5 份修订文档。

- **Smoke**: `bin=12.77–12.79 MB`, `wall=8.21s`（Tier 1 内 `9.29s`）, `max_rss=277MB`
- **Verify**: `Tier 1 12/12 PASS (260.1s)`, `test-state`（82/82）+ `test-state-runtime`（17/17）+ `test-native-declarations` 全过, 4 清单 `ownership=PASS`, `unref 0f/0e (12441/12496)`

## 核心改动

- **`$ref.` 槽位与 `sync`/并发放行**：`resolve_ref_item.zx` 改用 `$ref.<owner>:<name>` 标识，[binding.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/zx/analysis/analyzer/stores/binding.zx) 与 `ir/canonical/stores/{path,declarations}.zx` 放行 `$ref.` `Kind.NativeReference` 槽位；`owned_refs.zx` / `signatures/check.zx` / `capabilities.zx` 按 `.d.zx` 的 `sync` 放行 `sync: true` `ref` 的 `concurrent` 原生函数并继续拦截 `opaque` 与 `sync: false`。
- **`dispose` 推导与 `sync` 解析**：新增 [ref_sync.rx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/app_state/ref_sync.rx) + `RxCheckNativeRefSync` 门面与 [resolve_refs.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/store/resolve_refs.zig)（`49L`），由 `dispose` 推导并校验 `value_type` / `dispose_fn_id` / `sync`，并在 [prepare.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/prepare.zig) 将 `StateRef` 标识并入 `<State>` 授权集合。
- **应用级 `useRef` 降级与接线**：在 `rx/analysis/state_hooks/`（`extract_ref.zx`、`ref_target_name.zx`、`emit_binding_line.zx` 等）将 `useRef(db)` 降级为 `{ current: $__ref_<i>.value }` 并校验非顶层调用、重赋 `.current`（`loop` 状态块）与裸用 `ref`；[zx.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/mixed/zx.zig) 与 [state_hooks.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig) 生成 `writable = !rf.sync` 槽位。
- **测试与方案文档**：新增 [use_ref_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/state/use_ref_test.zig) 并更新 `create_ref_test.zig` 推导断言；随波合入 `AGENTS.md`、`todos_self_hosted.md`、`zx_state_hooks_plan.md`、`zx_design_doc.md` 与 `user_request.log` 的方案 A 修订。
- **Diff**：生产 `.zig` `+104L`（单文件最大 `+49L`，`resolve_refs.zig=49` / `zx.zig +28` / `state_hooks.zig +22`）；编译器新增 8 个纯 `.zx`/`.rx` 并更新 22 个 `.zx`/`.rx`；测试新增 `use_ref_test.zig`。
