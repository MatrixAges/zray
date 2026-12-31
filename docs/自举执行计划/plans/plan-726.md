# Plan 726 — `DX-112` + `DX-134` + `DX-132`

## 目标与范围

合并三项正交编译器与代码生成底座整改任务（走 `--diagnosis-gate`，不夹带删 Zig 自举迁移、零无关 `.zig` 改动、零新增越界、零 `worktree`）：

1. **`DX-112`（根除 `json_codec` 类型 ID 偏移引起的 `.zig-cache/cli-functions` / `bootstrap-functions` 增量缓存失配）**：将 `packages/genz/src/analysis/json_codec/codec/names/type_fn_name.zx` 从按易偏移的数字 `type_id` 拼接 `<prefix>_<id>` 升级为优先消费 `genz` 已预计算的无碰撞结构/名义类型哈希名 `names[id]`（`<prefix>_<typ_hash>`，单文件无共享表模式 `names == null` 时回退数字 ID），打通 `types/definitions/json_codec_origin.zx`（`in.source.names`）与 `expressions/system_op/{emit,json_codec}.zx`（`emit.cache.names`）两端透传，并递增 `packages/compiler/src/backends/zig/fingerprint/const.zx`（`v142 -> v143`）。
2. **`DX-134`（`genz` 融合 `x.concat(Array.filled(delta, v)).value` 原地几何扩容与尾区 `@memset` + 清理残留双临时切片拼接）**：在 `packages/genz/src/analysis/collections/{workflow,append}/` 识别未缓存单次消费的内联 `BinaryOperator.ArrayFilled(delta, fill_val)` 作为 `CollectionKind.Concat` 实参，跳过临时堆切片分配，直接将 `delta` 接入 `append/count.zx` + `memory.rx`（独占目标走 `reserveExclusive` 2 倍几何扩容、脱离目标走单次精确分配）并在 `append/concat.zx` 对新增尾区直接发射 `@memset(tail, fill_val)`；同步收敛 `normalize_recursive.zx`（内联 `Array.filled` 命中单次分配融合）、`ownership/loops/activations/push.zx`（消除 `trues`/`falses` 双临时 `Array.filled` 拼接，改为单次定长分配 + 前缀置 `true`）与 `bounds/fact_index.zx`，并在 `packages/test/tests/midend/cz1_compact_codegen_test.zig` 补齐运行结果与生成 Zig `@memset` 零临时分配断言回归。
3. **`DX-132`（`packages/compiler/src/rx/analysis/state_hooks/ast_lower/` 53 个文件全量升级为 `mut buf: AstBuf` / `mut pool: AtomPool` 原地构建）**：保持对外仅有的两个纯值入口 `lower_ast.zx` 与 `build_listener_ast.zx` 公开签名 100% 不变，将子目录内全部内部 `AstBuf` / `AtomPool` 节点与语句构造辅助函数从按值传参 + `copy(buf.*)` 克隆返回全面升级为 `mut buf: AstBuf` / `mut pool: AtomPool` 原地修改（返回生成的节点/块 ID 或轻量元数据），彻底消除 53 个文件中的冗余 `copy(buf.expressions.*)`、`copy(buf.blocks.*)` 与 `copy(pool.*)`。

## 共享辅助函数与互斥 `--owns` 并发轨道（3 轨并行，`Model="Gemini Hydrogen (High)"`，`Workspace="inherit"`）

无跨轨共享新建辅助函数；三轨文件与目录边界严格互斥：

- [x] **轨 A（`DX-112`）** — `--owns`: `packages/genz/src/analysis/json_codec/`, `packages/genz/src/analysis/expressions/system_op/`, `packages/genz/src/analysis/types/definitions/json_codec_origin.zx`, `packages/compiler/src/backends/zig/fingerprint/const.zx`
    - 扩展 `type_fn_name.zx` 支持 `names?: string[]`，打通 `json_codec/model.zx`、`json_codec_origin.zx`、`json_codec/codec/*.zx`（17 处）与 `expressions/system_op/{model,emit,json_codec}.zx`（2 处），升级 `fingerprint/const.zx` 至 `zxc.zig.input.v143`。
- [x] **轨 B（`DX-134`）** — `--owns`: `packages/genz/src/analysis/collections/workflow/`, `packages/genz/src/analysis/collections/append/`, `packages/genz/src/analysis/tasks/parallel/execute/{dispatch_collection.rx,dispatch_expr_core.rx,dispatch_expr_ops_a.rx,dispatch_value_mode_ext.rx}`, `packages/genz/src/analysis/bounds/fact_index.zx`, `packages/compiler/src/zx/analysis/semantic/normalizing/normalize_recursive.zx`, `packages/compiler/src/zx/ownership/loops/activations/push.zx`, `packages/test/tests/midend/cz1_compact_codegen_test.zig`
    - 在 `collections/workflow` + `collections/append` 融合 `Concat(ArrayFilled(delta, v))` 为容量扩展 + 尾区 `@memset`；
    - 收敛 `normalize_recursive.zx` 与 `ownership/loops/activations/push.zx`，核查 `fact_index.zx`，并在 `packages/test/tests/midend/cz1_compact_codegen_test.zig` 新增编译+运行+生成 Zig 结构断言单测。
- [x] **轨 C（`DX-132`）** — `--owns`: `packages/compiler/src/rx/analysis/state_hooks/ast_lower/`
    - 保持 `lower_ast.zx` 与 `build_listener_ast.zx` 外部纯值输入输出契约不变，自底向上将内部全部 `AstBuf`/`AtomPool` 辅助函数重构为 `mut buf: AstBuf` / `mut pool: AtomPool` 原地更新，清零内部 `copy(buf.*)` / `copy(pool.*)`。

## 串行验证与收口清单（仅主控执行）

- [x] 根 `zig build`（验证 `v143` 后无清缓存增量构建稳定通过）、`packages/compiler` `zig build test`、`packages/cli` `zig build test -j2`
- [x] `packages/test` 目标单测：`test-cz1`、`test-state`（`150/150`）、`test-standard-json`（全 4 路由 `typed_pilot`/`extended`/`conformance`/`execution`）
- [x] `packages/compiler` `bootstrap-stage`（`w726-stage1` `16,936,720 B`，净减 `-16,416 B`）+ 空闲隔离 `scripts/smoke_stage1.py`（`12.16s / 291 MB PASS`）
- [x] 全仓 7 清单 `--report-unreferenced --workspace --fail-on-findings`（`unref == 0`）、`check_repo_rules.py --base HEAD --check-serve`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`
- [x] 更新 `docs/todos_self_hosted.md`（勾选 `[x] DX-112`、`[x] DX-134`、`[x] DX-132`）、`docs/自举执行计划/waves/wave-726.md` 与 `docs/自举执行计划/HANDOFF.md`，全量提交并推送 `origin/master`
