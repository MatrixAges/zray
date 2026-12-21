# Plan 555: `BP-1` 内建/扩展属性 `snake_case` 双名兼容与过渡 `stage0` 晋升

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `BP-1` · 方案：[docs/zx_builtin_properties_snake_case_plan.md](../../zx_builtin_properties_snake_case_plan.md)
> 门禁：`--diagnosis-gate`（纯语言命名双名兼容与测试，零手写 Zig 改动、零新 IR、零额外堆分配、`op_switch <= 0`、`ptrCast <= 0`、`entries <= 0`、`unref_repo == 0f/0e`）；验收三阶段逐字节不动点（`w555-stage1 == w555-stage2 == w555-stage3`）、空闲隔离连续 3 次 `smoke_stage1.py <= 11.4s`（`<= 12.0s / <= 1200 MB`）、`test-ergonomics` + `test-rx-text` + `test-state` + `compiler zig build test` + `doc_examples_drift_test` 全绿并晋升过渡 `stage0`。

## 一、架构与共享接口约定

1. **单一共享规范化函数**：在 `packages/compiler/src/zx/analysis/analyzer/expressions/projections/builtin/normalize_name.zx` 落地 `normalizeName(name: string): string` 并经同目录 `index.zx` 导出，将全量 67 项旧驼峰内建/扩展属性名映射为规范 `snake_case`（未知名称原样透传）。
2. **所有内部匹配统一使用规范 `snake_case`**：ZX/RX 入口处先完成对象字段判定（严禁对 `Kind.Object` 用户声明字段做规范化，确保 `isNull`/`is_null` 同名用户字段始终优先），再对内建属性名调用 `normalizeName`；所有子处理器统一只匹配规范 `snake_case` 字面量，为后续 `BP-4` 一键下线旧驼峰兼容铺路。
3. **暂不改诊断文案与 AST 合成节点**：`builtin/const.zx` 报错文案留待 `BP-3` 与旧测试断言同步切换；`rx/analysis/state_hooks/ast_lower/*.zx` 合成字段留待 `BP-2` 与全仓源码同步切换；严禁触碰 `packages/genz` 发射的 Zig 原生名（`@tagName`、`@byteSwap`、`@bitReverse`、`std.math.isFinite`/`isPowerOfTwo`）与带括号方法名。

## 二、严格互斥 2 轨并发清单（`Model="Gemini Helium (High)"`, `Workspace="inherit"`）

- [x] **Track A（`BP-1` ZX 侧 15 文件 — OWNS: `packages/compiler/src/zx/analysis/analyzer/expressions/{projections/builtin/**,traversal/projection.zx,hints/project.zx}`）**
    - 新建 `projections/builtin/normalize_name.zx`（覆盖全部 67 项旧驼峰 → `snake_case` 映射）并在 `builtin/index.zx` 导出 `normalizeName`
    - 更新 `resolve.zx`、`optional.zx`、`scalar.zx`、`scalar_builtin.zx`、`float_builtin.zx`、`byte.zx`、`byte_name.zx`、`sequence.zx`、`string_builtin.zx`、`tagged.zx`、`vector.zx`、`type_constant.zx`、`traversal/projection.zx`、`hints/project.zx` 接入 `normalizeName` 并全部匹配规范 `snake_case`（保留 `const.zx` 现有文案至 `BP-3`）
- [x] **Track B（`BP-1` RX 侧 7 文件 + `BP-1` 67 项正反例测试 — OWNS: `packages/compiler/src/rx/analysis/{inference/fields/**,inference/expr/comp/union_field.zx,condition/walk.zx,state_hooks/memo_deps_field.zx}`, `packages/test/tests/ergonomics/builtin_properties_test.zig`）**
    - 在 `inference/fields/{builtin,builtin_scalar,builtin_seq,plan}.zx`、`inference/expr/comp/union_field.zx`、`condition/walk.zx`、`state_hooks/memo_deps_field.zx` 接入 `@/zx/analysis/analyzer/expressions/projections/builtin` 的 `normalizeName` 并切换内建匹配为规范 `snake_case`（严禁对已声明对象字段做规范化）
    - 在 `packages/test/tests/ergonomics/builtin_properties_test.zig` 补齐 67 项 `snake_case` 全覆盖（含 `unsafe_utf8_string`、`to_f32_bits`/`to_f64_bits`、`reduce_*`、`bit_width`/`byte_size`）、RX `<If>` `.is_null`/`.is_not_null` 条件收窄与 `UserObjSnake { is_null: bool }` 字段遮蔽优先测试（同时保持现有驼峰测试全绿）

## 三、主控串行集成、晋升过渡 `stage0` 与全量验收

- [x] 核查 2 轨交付并立即清理子会话；经 `w554-stage3` 编译校验格式与 lint
- [x] 清缓存执行三阶段自编译不动点（`w555-stage1 == w555-stage2 == w555-stage3`，`ReleaseSmall`），刷新 `packages/cli/zig-out/bin/zxc` 并晋升过渡 `stage0`（固定 `.cleanup-keep`）
- [x] 跑通 `test-ergonomics`、`test-rx-text`、`test-state`、`test-fs2b`、`test-fs2c`、`test-m2a`、`test-m2b`、`packages/compiler zig build test -j2 -Dgenerated-partitions=0` 与 `doc_examples_drift_test.ts`
- [x] 空闲隔离连续 3 次运行 `smoke_stage1.py --bin .zig-cache/verification-tmp/w555-stage3/bin/zxc-bootstrap --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0` 验证稳态 `<= 11.4s`（实测 `10.97s / 10.99s / 10.97s`，均值 `10.98s`）
- [x] 全仓 `format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin ...` 全绿，勾选 `todos_self_hosted.md` `BP-1` `[x]`，更新 `plan-555.md`、`wave-555.md`、`HANDOFF.md` 并提交推送
