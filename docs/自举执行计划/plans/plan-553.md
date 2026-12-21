# Plan 553: `SH1-C` 彻底退役 `packages/dsl`（收口 `SH-Phase 1`）+ `SH4-B`/`SH4-G` 吸收 `rx/analysis` 残留业务逻辑至纯 RX/ZX

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `SH-1`（`SH1-C`: `packages/dsl` 退役与 `Gateway`/Schema 纯 RX/ZX 统一，完成后整个 `SH-Phase 1` 勾选 `[x]`）+ `SH-4.1`/`SH-4.3`（`SH4-B`: `prepare.zig`/`project.zig`/`expression.zig` 与 `SH4-G`: `mixed/{zx,ahead,listeners}.zig` 核心业务逻辑吸收）。
> 门禁：`--wave-gate`（生产 `.rx`/`.zx` 新增 `>= 3,000` 行且有效新增 `>= 1,500` 行，零注水、`op_switch <= 0`、`MAX_SINGLE_ZIG <= +50`、`entries.zig == +0`）；验收三阶段自编译逐字节不动点（`w553-stage1 == w553-stage2 == w553-stage3`）、空闲隔离连续 3 次 `smoke_stage1.py <= 11.4s`（`<= 12.0s` / `<= 1200 MB`）、全套回归（含 `compiler test`、`rx` 全部测试、14 组 `packages/test` 套件、文档漂移）与 `AUDIT=PASS POW=PASS`。

## 一、迁移范围与架构约定

1. **`SH1-C` 彻底退役 `packages/dsl/`（-780L Zig）与 `Gateway`/Schema 纯 RX/ZX 统一**
    - 将仅余的 POD XML AST 与诊断类型（`packages/dsl/src/ast.zig`、`diagnostic.zig`）通过 `git mv` 移入 `packages/compiler/src/rx/`（保持 `git diff -M` 单文件净增 `<= 0`），物理删除 `packages/dsl/` 全部剩余文件（`root.zig`、`attributes.zig`、`children.zig`、`element.zig`、`xml/root.zig`、`examples/rules.zig`、`build.zig`、`build.zig.zon`、`README.md`）并清除根 `build.zig`、`compiler/build*`、`cli/build*` 中的 `.dsl` 依赖。
    - 将 `rx/analysis/gateway.zig` 的 `dsl.validate` 与 `std.fmt.parseInt` 完整吸收至 `packages/compiler/src/rx/analysis/gateway/routes/`（全量校验 `Gateway`/`Group`/`Route` 属性、空 `<Group>`、文本节点、整数/协议/安全枚举解析）。
    - 将 `rx/{root,schema,steps,modules}.zig` 对 `dsl.schemaWith`/`dsl.refine`/`dsl.validate` 的依赖完整迁入 `packages/compiler/src/rx/schema/` 纯 RX/ZX（复用既有 `generated_rx_facade`，保持 `rx.ast`/`rx.Diagnostic`/`rx.XmlResult`/`rx.validateModulePaths`/`rx.validateView`/`rx.gateway.*`/`rx.flow.*` 对外 API 兼容，`cli` 与测试零破坏）。
2. **`SH4-B` 吸收 `rx/analysis/project/prepare.zig`、`project.zig` 与 `expression.zig` 残留业务逻辑**
    - 经既有 `RxPrepareFlow`、`RxExpressionScope`、`RxScanAppStateImports` 路径（零新 `<Case>`、`op_switch <= 0`），将 `prepare.zig` 的 `hasTx`/`rewriteTx` 事务重写、`prepareDispatch`/`prepareEmit`/`prepareProvider` 展平与 `extractStoreGetters`/`quoteAttrValue`/`appendValueCall`/`appendSyntheticCall`、`state_identities` 收集，以及 `project.zig` 的 `compactReachableRx` 压缩重映射、`normalize` `.state.zx` 分区、`AppStateResolver` 依赖环解析和 `expression.zig` 的 `Scope.pathText`/`resolveContexts` 迁入纯 RX/ZX，大幅瘦身上述 3 个 `.zig` 文件。
3. **`SH4-G` 吸收 `rx/analysis/project/mixed/{zx,ahead,listeners}.zig` 残留业务逻辑**
    - 经既有 `RxMixedImportBindings`/`RxMixedCallees`/`RxScanFlowContexts`/`RxPlanCapRewrite`/`RxListenerOp` 路径（零新 `<Case>`、`op_switch <= 0`），将 `mixed/zx.zig` 的 `collectImports`（`.state.zx`/generator/cursor 校验）、`Callees.load`（callee-store 权限与本地 tx 标记）、`compileDispatch`/`compileDispatchWithListener` 规划与 `Cursor` 方法/输出重映射规划，`mixed/ahead.zig` 的 `prepareFlow` 未满足上下文元组包装规划，以及 `mixed/listeners.zig` 的 `collectListenerImports` 校验规划、`resolveTargetDef` 与 `finalizeGroup` 规划迁入 `context/`、`state_hooks/`、`listener_plan/` 纯 RX/ZX。

## 二、Stage 553-A 严格互斥 3 轨并发清单（`Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`）

- [x] **Track 1（`SH1-C`: 退役 `packages/dsl` + `Gateway`/Schema 纯 RX/ZX — OWNS: `packages/dsl/**`, `packages/compiler/src/rx/{root,schema,steps,modules,ast,diagnostic}.zig`, `packages/compiler/src/rx/{facade,schema,syntax_adapter}/**`, `packages/compiler/src/rx/analysis/gateway*`, `packages/compiler/src/zx/frontend/format_xml.zig`, `packages/compiler/src/zx/modules/unreferenced.zig`, `packages/cli/src/cli/rx/collection.zig`, `build.zig`, `packages/compiler/build*`, `packages/cli/build*`）**
    - `git mv` POD `ast.zig` / `diagnostic.zig` 至 `compiler/src/rx/`，全量迁出 `Gateway` 与 `Module` schema 校验逻辑至纯 RX/ZX，物理删除 `packages/dsl/` 及全部 `.dsl` 构建依赖
- [x] **Track 2（`SH4-B`: `prepare.zig` / `project.zig` / `expression.zig` 业务逻辑吸收 — OWNS: `packages/compiler/src/rx/analysis/project/{prepare.zig,prepare/**,compact/**}`, `packages/compiler/src/rx/analysis/{project.zig,expression.zig,expression/**,facade/**}`）**
    - 吸收 `prepare.zig` (`rewriteTx`/`prepareDispatch`/`prepareEmit`/`prepareProvider`/`extractStoreGetters`/`quoteAttrValue`/`state_identities`)、`project.zig` (`compactReachableRx`/`normalize`/`AppStateResolver`) 与 `expression.zig` (`Scope.pathText`/`resolveContexts`) 至纯 RX/ZX（`op_switch <= 0`、`MAX_SINGLE_ZIG <= +50`）
- [x] **Track 3（`SH4-G`: `mixed/{zx,ahead,listeners}.zig` 业务逻辑吸收 — OWNS: `packages/compiler/src/rx/analysis/project/mixed/**`, `packages/compiler/src/rx/analysis/{context,state_hooks,listener_plan}/**`, `packages/compiler/src/rx/analysis/execution_facade/{mixed.zx,dispatch_mixed.rx}`）**
    - 吸收 `mixed/zx.zig` (`collectImports`/`Callees.load`/`compileDispatch*`/`Cursor` 规划)、`mixed/ahead.zig` (`prepareFlow` 上下文包装规划) 与 `mixed/listeners.zig` (`collectListenerImports`/`resolveTargetDef`/`finalizeGroup` 规划) 至纯 RX/ZX（`op_switch <= 0`、`MAX_SINGLE_ZIG <= +50`）

## 三、主控串行集成与全量验收

- [x] 核查 3 轨交付与 `audit_wave.py --base HEAD --wave-gate`（确认 `prod_rxzx_add >= 3,000`、`eff_rxzx_add >= 1,500`、`op_switch <= 0`、`MAX_SINGLE_ZIG <= +50`、`unref_repo=0f/0e`；若不足则在同工作树追加 Stage 553-B）
- [x] 串行执行三阶段自编译不动点（`w553-stage1 == w553-stage2 == w553-stage3`，`ReleaseSmall`）并刷新 `packages/cli/zig-out/bin/zxc`
- [x] 跑通全套 14 组 `packages/test` 套件 + `packages/test` `rx` 专项（`test-rx-text` 等）+ `packages/compiler zig build test -j2 -Dgenerated-partitions=0` + `doc_examples_drift_test.ts`
- [x] 空闲隔离连续 3 次运行 `smoke_stage1.py --bin .zig-cache/verification-tmp/w553-stage3/bin/zxc-bootstrap --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0` 验证稳态 `<= 11.4s`
- [x] 全仓 `format.mjs --check`、`check_repo_rules.py`、`audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin ...` 全绿，勾选 `SH1-C` / `SH-1` / `SH-Phase 1` `[x]`，更新 `todos_self_hosted.md`、`wave-553.md`、`HANDOFF.md` 并全量提交推送
