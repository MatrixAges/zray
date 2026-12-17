# Wave 490: 自举 Store 表并集与监听器目标解析并统一混合导入收集（`-180L` Zig）

**结论**：将 [effect_hooks.zig](../../../packages/compiler/src/rx/analysis/project/mixed/effect_hooks.zig) 与 [listeners.zig](../../../packages/compiler/src/rx/analysis/project/mixed/listeners.zig) 中的 Store 表并集去重合并与监听器目标解析/载荷一致性校验迁入 [listener_plan/{union_stores,resolve_target}.zx](../../../packages/compiler/src/rx/analysis/state_hooks/listener_plan/model.zx) 并接入 `RxListenerOp`，合并延迟包装公共辅助 `buildDeferWrapperPub`，让 [state_hooks.zig](../../../packages/compiler/src/rx/analysis/project/mixed/state_hooks.zig) 事务标记函数复用 [zx.zig](../../../packages/compiler/src/rx/analysis/project/mixed/zx.zig) `linkSimpleFn`，并在 `zx.zig` 与 `listeners.zig` 之间统一 `HookNameLists` 与 `collectContextCallees` 公共导入逻辑，净减 `180` 行生产 Zig。`zxc-bootstrap` 保持 `12.86 MB`，`AUDIT=PASS POW=PASS`。

- **Self-Hosting / Perf**: `PROD_ZIG +282/-462`（`NET=-180`, `DEL_FILES=0`, `MAX_SINGLE=-24` `<= 0`, `SEED_NET=0`, `EFF_RX_ZX +236`, `unref=0`）；`STAGE1_SMOKE=PASS`（`wall=11.83s`, `max_rss=331MB`, `bin=12.86MB` <= `13.00MB`）
- **Verify**（基于 `w485-stage3` 编 `w490-stage1`）：`compiler test`（`ReleaseSmall`, `1m17s`）全过；`packages/cli` 构建与单测（`ReleaseSmall`, `1m29s`）全过；`packages/test` `state-tests` **119/119**（含 `s4a`/`s4b2`/`s5a` 基准）、`test-rx-inference` / `test-rx-text` / `test-rx-cli`（CLI `11/11` + Store `16/16` + native `8/8` + disk `9/9` + watch `1/1` + S0–S5c E2E `33/33`）全部通过；`zxc lint packages/compiler/src` 0 错；`npm run test:rules` **49/49**；`REPO_RULES=PASS`；`AUDIT=PASS POW=PASS`

## 核心改动

- **Store 表并集与监听器目标解析自举（`state_hooks/listener_plan/`）**：在 `RxListenerOp` 新增 `UnionStores` 与 `ResolveTarget` 接管跨函数 Store 槽位并集合并及 `slice_action`/`action_ref`/`event_name` 目标匹配与载荷校验。
- **混合导入与包装公共逻辑收口（`rx/analysis/project/mixed/`）**：抽炼 `effect_hooks.zig` `buildDeferWrapperPub`，消除 `state_hooks.zig` `appendTxMarkerFn` 手工 IR 构造，在 `zx.zig` 与 `listeners.zig` 合并 9 类 `std:state` hook 名称表收集与 `collectContextCallees`。
- **Diff**: `总 Zig 净删行 -180`（`+282/-462`：`listeners.zig -90L`、`effect_hooks.zig -36L`、`zx.zig -30L`、`state_hooks.zig -24L`），`单文件最大 Zig 净增 -24`，`seed Zig 净变 +0`；零 `--serve` 或 worktree 残留。
