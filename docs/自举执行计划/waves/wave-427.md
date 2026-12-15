# Wave 427 (`S5b-1`: `useEffect` Post-Commit Transactional Outbox)

**结论**：完成 `S5b-1`——实现 `useEffect(fn)` 事务后置 Outbox 全链路支持：抽取并发/纯逻辑校验、环境按值捕获与 `__ZxEffEnv` 结构化生成、事务内 FIFO 入队与嵌套回滚整批丢弃、提交后同步 drain 执行与 `State`/`useRef`/`std:fs` 副作用触发，并修复 `genz` 指针常量属性（Zig 0.17.1 `attrs.const`）与已指针 env 传参判定、以及 `rewrite_ctx.zx` 局部 `useRef` 复合赋值解糖缺陷。

- **Stage1 & Verify**：`w427-stage1`（`-Doptimize=ReleaseSmall`）`BIN=13,324,944 B`（`12.71 MB` <= `13,631,488 B`），`Segment __TEXT=13,110,536 B < 13,418,496 B`；`smoke_stage1.py` `wall=10.55s max_rss=330MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；`test-state` `109/109`（0 泄漏；`[S5a MT State bench]` `ops_1t=54,207,152/s ops_4t=13,805,004/s ops_8t=14,090,708/s`）、`test-state-runtime` `29/29`（`[S5a HTTP Gateway bench]` `reqs=960 elapsed_ms=113 rps=8,504`）、`test-gateway` `9/9 + 90/90`、`test-rx-state-app` `8/8`、`test:rules` `44/44`；`TIER1_VERIFY=PASS (12/12)`、`format:check` `exit=0`、`REPO_RULES=PASS`、`AUDIT=PASS (unref_repo=0f/0e)`。

## 核心改动

1. **编译器 `useEffect` 抽取、契约校验与双程序 AST 降级（`packages/compiler/src/rx/analysis/state_hooks/`、`project/mixed/effect_hooks.zig`）**：新增 `extract_effect.zx` / `walk_effects.zx` / `effect_wrapper_ir.zx` 与 `ast_lower/effect_*.zx`、`rewrite_ctx.zx`（同时将局部 `useRef` `+=` 等复合赋值解糖为读-算-`StoreSet` 写），在 `effect_hooks.zig` 联动编译并链接事务/即时执行包装与独立 `__zx_effects` 程序。
2. **Epoch Outbox 与请求期事务执行生成（`packages/genz/src/analysis/{store,gateway}/`）**：新增 `effect_queue_box.zx`、`effect_drain.zx`、`effect_adapter*.zx`、`effect_invoke*.zx`、`clone_effect_*.zx` 与 `run_or_defer_effect*.zx`，实现事务内队列缓冲、嵌套内层提交不提前触发、回滚释放且零执行、提交后与 `useRequest`/`ReadOnly` 路径按 FIFO 顺序 drain 并修复 Zig 0.17.1 `attrs.const` 与 `&env` 指针重复取址问题。
3. **编译契约正反例与多宿主 E2E 回归（`packages/test/tests/state/`）**：新增 `effect_hooks_test.zig` 覆盖环境变量捕获、多 effect 排序、非法控制流/返回值拦截等编译诊断；在 `runtime_e2e_test.ts` 补齐 Node 嵌套事务提交/回滚/提交后异常传播/`State`+`useRef` 变更及 CLI `ReadOnly`+`std:fs` 端到端用例。

- **Diff**：`PROD_ZIG +650 -14 NET=+636 (SEED_NET=+0)`，`EFF_RX_ZX +6677 (eff +6955/-278, raw +9859/-383 net +9476, new_files=42, unref_repo=0f/0e)`。
