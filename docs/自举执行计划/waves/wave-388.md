# Wave 388: S3b-1 `*.state.zx` 中的 `createRef` 解析、导入与语义校验

**结论**：在 `*.state.zx` 前端解析与 `rx/analysis/app_state` 语义分析中完整实现 `createRef`（支持可选 `<T>`、`{ init, dispose }` 箭头初始化与 `dispose` 导入、命名/默认导出及别名重名检测、owned/borrowed 匹配与 `std:state` 导入校验），并通过 `test-state`（含 `create_ref_test.zig`）、`test-state-runtime`（17/17）、`test-native-declarations`、4 清单 `ownership total=0` 与 `Tier 1 12/12` 验证；`[ ] S3` 待下波 `S3b-2`（`useRef` 降级、Zig 运行时与 `opaque` 退役）收口后勾选。

- **Smoke**: `bin=12.77 MB`, `wall=8.60s`（Tier 1 内 `8.15s`）, `max_rss=278MB`（`276–278MB`）
- **Verify**: `Tier 1 12/12 PASS (216.3s)`, `test-state` + `test-state-runtime`（17/17）+ `test-native-declarations` 全过, 4 清单 `ownership total=0`, `unref 0f/0e (12433/12488)`, 23 受改 `.zx`/`.rx` `lint=PASS`

## 核心改动

- **`createRef` 前端解析**：在 `packages/compiler/src/zx/frontend/parser/app_state/` 新增 `parse_ref.zx`、`parse_ref_options.zx`、`parse_ref_init.zx`、`parse_ref_finish.zx`、`parse_ref_type.zx` 与 `RefDecl`，支持 `createRef<T>()` 与 `createRef({ init, dispose })` 命名/默认导出，并在 `parse_state.zx`/`classify_named_export.zx`/`is_duplicate_export.zx` 纳入校验。
- **语义校验与导出模型**：新增 `rx/analysis/app_state/resolve_refs.zx`、`resolve_ref_item.zx`、`find_dispose_import.zx`（并拆出 `resolve_constants.zx` 控制行数），校验 `<T>` 为 `Kind.NativeReference`、owned 必填 `{ init, dispose }`、borrowed 禁填选项、`dispose` 指向原生具名导入及 `"std:state"` 导入约束。
- **薄 `.zig` 接线与测试**：在 `app_state.zig`（`+27L`）、`store.zig`（`+1L`）与 `project/prepare.zig` 透传 `StateRef` / `refs`；新增 `packages/test/tests/state/create_ref_test.zig` 覆盖 owned/borrowed/default 解析及 10 类负例。
- **Diff**：生产 `.zig` `+28/-0`（`app_state.zig +27`、`store.zig +1`、`project/prepare.zig +1/-1`）；编译器新增 9 个纯 `.zx` 并更新 14 个 `.zx`/`.rx`；测试新增 `create_ref_test.zig` 并更新 `tests/state/root.zig`。
