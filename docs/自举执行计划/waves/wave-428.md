# Wave 428 (`S5b-2`: `createListener` / `<Emit>` / `useEmit` 与编译期监听环路检测)

**结论**：完成 `S5b-2`——实现 `createListener({ on, run })`（支持事件字符串、`createAction` 与 `slice.actions.<reducer>` 目标及 `.listener.zx`/同文件 `.state.zx` 定义）、RX `<Emit>`、ZX `useEmit()`（含顶层/`if`/`useEffect` 与事务后置同步 Outbox 协同与回滚丢弃）、Kahn 拓扑编译期监听环路检测以及 CLI `*.listener.zx` 自动发现。

- **Stage1 & Verify**：`w428-stage1`（`-Doptimize=ReleaseSmall`）`BIN=13,324,944 B`（`12.71 MB` <= `13,631,488 B`），`Segment __TEXT=13,110,536 B < 13,418,496 B`；空闲 `smoke_stage1.py` `wall=9.38s max_rss=333MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；`test-state` `114/114`（0 泄漏）、`test-state-runtime` `31/31`（含 `S5b-2` Node & CLI E2E）、`test-gateway` `9/9 + 90/90`、`test-rx-state-app` `8/8`、`test:rules` `44/44`；Tier 1（`verify_tier1.py --skip-core` + `compiler`/`pkgs`/`cli` + `smoke_stage1`）`12/12 PASS`、`format:check` `exit=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## 核心改动

1. **监听前端解析、目标归并、拓扑判环与结构化 AST/IR 生成（`packages/compiler/src/zx/frontend/parser/app_state/`、`rx/analysis/{app_state,state_hooks}/`、`rx/analysis/project/mixed/listeners.zig`）**：支持 `.listener.zx` 及 `.state.zx` 中的 `createListener` 解析、载荷类型一致性校验、`scan_listener_triggers.zx` 出边扫描、`check_listener_cycles.zx` 判环并输出拓扑序，`build_listener_ast.zx`/`listener_dispatch_ir.zx`/`listener_tx_wrap_ir.zx` 生成独立监听调度的结构化 AST 与 IR（零字符串模板），并接入 `zx.ir.canonical.stores.call` `.transaction` 内部转发豁免。
2. **RX `<Emit>`、ZX `useEmit()` 与事务 Outbox 协同（`packages/compiler/src/rx/analysis/project/{prepare.zig,mixed/}`、`state_hooks/`）**：接通 `<Emit event value>` 与 `useEmit()`（含 `extract_effect.zx` 排除 `emit_vars` 避免 `useEffect` 环境误捕获），按有无事务统一接入后置同步 drain，提交先可见、回滚整批丢弃监听与副作用，并确保同文件 `export type` 别名及多监听文件无函数名冲突。
3. **CLI 监听自动发现与全链路单测/E2E（`packages/cli/src/cli/rx/collection*`、`packages/test/tests/state/`）**：在 CLI 集合收集阶段自动扫描项目内 `*.listener.zx`；新增 `listener_hooks_test.zig` 覆盖正反契约、同文件监听及 5 类监听环路拦截，并在 `runtime_e2e_test.ts` 验证 Node 链式触发/事务回滚及 CLI `std:fs` 监听持久化行为。

- **Diff**：`PROD_ZIG +1749 -252 NET=+1497 (SEED_NET=+0)`，`EFF_RX_ZX +2517 (eff +2617/-100, raw +3667/-110 net +3557, new_files=15)`。
