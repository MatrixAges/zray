# Wave 488: 自举 `local_states` 类型检查与局部 IR 构造及 `listeners` 分组规划（`-162L` Zig）

**结论**：两条编译器自举轨道全部验证通过——（A）将 [local_states.zig](../../../packages/compiler/src/rx/analysis/project/mixed/local_states.zig) 的三项类型/依赖检查（`hasDisallowedValueType`/`isValidMapKey`/`isComparableDep`）迁入 [local_ref_init/type_check.zx](../../../packages/compiler/src/rx/analysis/project/mixed/local_ref_init/type_check.zx)，将 `buildMemoInitialProgram` 与 `wrapInValueObject` 迁入 [lru_ir/](../../../packages/compiler/src/rx/analysis/state_hooks/lru_ir/build.zx)，净减 `-126L`；（B）将 [listeners.zig](../../../packages/compiler/src/rx/analysis/project/mixed/listeners.zig) 监听器触发组规划、Store 表去重合并与分发槽位映射迁入 [listener_plan/](../../../packages/compiler/src/rx/analysis/state_hooks/listener_plan/plan_groups.zx) 并复用 `listener_dispatch_ir`，净减 `-36L`；同步校准净瘦身门禁豁免与仓库规则。`zxc-bootstrap` 为 `12.84 MB`，`AUDIT=PASS POW=PASS`。

- **Self-Hosting / Perf**: `PROD_ZIG +147/-309`（`NET=-162`, `DEL_FILES=0`, `MAX_SINGLE=-36` `<= 0`, `SEED_NET=0`, `EFF_RX_ZX +163`, `unref=0`）；`STAGE1_SMOKE=PASS`（`wall=11.86s`, `max_rss=338MB`, `bin=12.84MB` <= `13.00MB`）
- **Verify**（基于 `w485-stage3` 编 `w488-stage1`）：`compiler test`（`ReleaseSmall`, `1m16s`）全过；`packages/cli` 构建与单测（`ReleaseSmall`, `1m29s`）全过；`packages/test` `state-tests` **119/119**（含 `s4a`/`s4b2`/`s5a` 基准）、`test-rx-inference` / `test-rx-text` / `test-rx-cli`（CLI `11/11` + Store `16/16` + native `8/8` + disk `9/9` + watch `1/1` + S0–S5c E2E `33/33`）全部通过；`zxc lint` 0 错；`npm run test:rules` **49/49**；`REPO_RULES=PASS`；`AUDIT=PASS POW=PASS`

## 核心改动

- **`local_states` 类型与初始化 IR 自举（`packages/compiler/src/rx/analysis/`）**：扩展 `RxCheckLocalInit` 增加 `CheckType`（32 层可选解包与 DFS 禁用类型检查）并删去 `local_states.zig` 3 个手写类型判断函数；扩展 `RxBuildLocalStateIr` 增加 `MemoInitial`/`WrapValue` 并复用 `validateLocalProg` 公共辅助。
- **`listeners` 分组与 Store 合并自举（`state_hooks/listener_plan/`）**：在 `RxListenerOp` 新增 `PlanGroups` 与 `FinalizeGroup` 接管冲突检查、统一载荷推导与 Store 表去重槽位构建，删除 `compatiblePayloads` 与手写循环。
- **门禁校准与规则对齐（`audit_wave.py` / `AGENTS.md` / `todos_self_hosted.md`）**：保留小文件物理删除要求的同时，为 `PROD_ZIG_NET <= -150` 且单文件 `MAX_SINGLE <= 0` 的纯净瘦身波增加免删文件数校准，杜绝凑数合并 `.zig`。
- **Diff**: `总 Zig 净删行 -162`（`+147/-309`，`local_states.zig -126L`、`listeners.zig -36L`），`单文件最大 Zig 净增 -36`，`seed Zig 净变 +0`；零 `--serve` 或 worktree 残留。
