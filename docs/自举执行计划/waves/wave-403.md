# Wave 403 (`S2-rev` 第一波)

**结论**：完成方案 A `S2-rev` 第一波（编译器无状态效应模块直调 + 双形态兼容窗口 + 纯洁性硬拦截 + `<Provider>` 精确单态化 + `createRef` 直接导出初始化），并完成全冷三阶段位一致固定点晋升（`w403-stage3`）、Tier 1 `12/12` 全绿与 `calc.zx` 端到端基准验收；随批收口并行前置的 `H-barrel` 规则/诊断基线文档变更。

- **Smoke**：`wall=8.71s`, `max_rss=279MB`, `bin=12.99MB` (`STAGE1_SMOKE=PASS`)；`w403-stage3` `13,620,416 B`（`Segment __TEXT=13,417,279 B`，距 `13,418,496 B` 红线余 `1,217 B`）。
- **Boot**：全冷三阶段位一致固定点 `SHA-256 = aaf8dfc76c95e95215c5ba3944c3c98a2921ea43b05ba895f4f4ae0bde27463c`（`stage1` `108.76s/1115.8MiB`、`stage2` `110.43s/1110.8MiB`、`stage3` `110.44s/1113.2MiB`）。
- **E2E (`calc.zx`)**：`--mode app --optimize small` 冷构建 `4.86s / 310.3 MiB`（`167,768 B`、`{"result":16}`）；改一行温构建 `0.68s / 170.4 MiB`（`{"result":24}`）；热重构建 `0.71s / 170.4 MiB`。
- **Verify**：`test-state` `89/89 PASS`；`test-state-runtime` `22/22 PASS`；`zxc lint --no-comments`（7 核心包）`exit=0`；4 manifest ownership `total=0`；`Tier 1` `12/12 PASS (657.4s)`；`REPO_RULES=PASS`；`AUDIT=PASS (diagnosis)`。

## 核心改动

1. **命名空间/具名/重导出直调解析**：更新 `packages/compiler/src/zx/modules/binding/select.zx` 与 `rx/analysis/store/{ref_init_imports,resolve_refs}.zig`，绑定去除 `__zx_cap_` 前缀的方法名并屏蔽命名空间上的 `useFs`/`useClock` 等能力 hook，保留双形态兼容及 `createRef` 直接导出初始化。
2. **效应传播与纯洁性拦截**：新增 `capability/has_effect.zx`，更新 `module/privates/{append_one,resolve}.zx` 与 `expressions/traversal/{imported/enter,calls/capability_target}.zx`，放行普通导出 ZX 与 `if`/`loop` 效应传播，硬拦截非 `use*` 私有纯函数与 `draft` updater/`reducer` 中的效应调用及句柄形参。
3. **Provider 单态化与测试**：更新 `validate_cap_provider.zx`、`cap_step_call.zx` 与 `pascal_to_snake.zx`（`log`/`logger` 归一及仅校验被调用方法），新增 `effect_module_direct_test.zig` 与 `runtime_e2e_test.ts` 正反例。

- **Diff**：`FILES_ZIG=2`（`+35/-2`, `NET=+33`）；`EFF_RX_ZX=+289`（`+527/-238`, raw `+726/-281`, `new_files=1`, `unref=0`）；四类越界 `0` 新增，`SEED_NET=+0`。
