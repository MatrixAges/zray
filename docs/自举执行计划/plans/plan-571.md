# Plan 571: `DX-28`/`AR-12` 自举收尾 + `DX-29` 返回别名 Soundness 修复 + `DX-30` Phase 1 自举标准库清单单一事实源 + `DX-31` Debug 生成器校验修复

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-28`（收尾 `[x]`）、`AR-12`（收尾 `[x]`）、`DX-29`（`[x]`）、`DX-30`（Phase 1：清单声明化与精准诊断，晋升 `w571-stage3` 后于下批 Phase 2 统一 `line_map.zx`/`render.zig`）、`DX-31`（`[x]`）。
> 前置：`Wave 570`（`05f3b318d`）已提交推送，固定 `stage0`：`.zig-cache/verification-tmp/w570-stage3/bin/zxc-bootstrap`（SHA-256 `35132b815d911c59cf4d9eb2c5176b2a86064fbce58a074788b7e29069cca338`，`14.24 MB`，空闲 3× `smoke_stage1.py` `11.32s / 11.34s / 11.27s`，均值 `11.31s`，峰值 RSS `432–434 MB`），已原生支持无 `_ =>` 枚举穷举 `match` 与 5 参数私有函数。
> 门禁：`--diagnosis-gate`（纯编译器/`genz`/`lint`/`std` 正确性与收尾波，严守 `AR-31` 不混杂删 Zig 迁移；零新公开语法、零新增 `op_switch`、`SEED_NET <= 0`、`unref == 0`、`REPO_RULES=PASS`、`AUDIT=PASS`、冷态三阶段逐字节不动点并确保空闲 3× `smoke_stage1.py <= 12.0s / <= 1200 MB` 不回退）。
> 策略：`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`），4 条严格互斥 `--owns` 轨道全并行派发；主控串行构建、测试与收口。

## 共享辅助与唯一归属清单（`AR-31`）

- 自举源码穷举枚举 `match` 收尾、私有函数元组凑参清理与 `advisory.zx` 嵌套 `Branch`/`Switch` + 命名常量收口：唯一归属 **Track 571A**。
- `genz` 返回值跨字段/容器元素别名化 `State` 切片 soundness 修复（`uniqueness` 转移摘要 + `loop_copy` 容器元素穿透）：唯一归属 **Track 571B**。
- `packages/std/modules.json` `"bootstrap": true` 单一事实源与 `delivery/` 未入包 `std:*` 精确诊断：唯一归属 **Track 571C**。
- `Debug` 模式下跨模块生成器模块 `validateExtending` 假失败修复：唯一归属 **Track 571D**。

---

## 并发执行轨道（4 轨严格互斥并行）

- [x] **Track 571A（`DX-28` + `AR-12` 自举收尾与 `advisory.zx` 两处小债清理）**
    - **OWNS**: `packages/compiler/src/zx/modules/intrinsic/state_api_name.zx`, `packages/compiler/src/rx/dependency_graph/diagnostic.zx`, `packages/compiler/src/verification/solver/status.zx`, `packages/compiler/src/zx/ir/canonical/validation/names/name.zx`, `packages/compiler/src/zx/modules/project/state/diagnostic.zx`, `packages/lint/src/semantic/shortcut/search_cond.zx`, `packages/lint/src/policy/advisory.zx`, `packages/lint/src/policy/model.zx`, `packages/test/tests/language/private_functions_test.zig`
    - 依托新 `stage0`（`w570-stage3`），检查并移除 `state_api_name.zx`、`dependency_graph/diagnostic.zx`、`verification/solver/status.zx`、`validation/names/name.zx`、`project/state/diagnostic.zx` 中已不可达的枚举 `match` `_ => ""` 兜底（仅对确实覆盖全部枚举成员的 `match` 移除 `_ =>`，保留真有未枚举成员的兜底）。
    - 在 `packages/lint/src/semantic/shortcut/search_cond.zx:162,179,224` 利用 5 参数上限将 `isFieldOf`/`matchRange`/`matchStop` 的 `[u32, u32]`/`[u32, u32, bool]` 元组凑参数绕写改回清晰位置参数，同步核查 `adapt_argument.zx` 确认其为公开导出 `export type Input`（非私有函数参数上限绕写）。
    - 同步清理行为健康诊断提示的 `packages/lint/src/policy/advisory.zx` 两处小债：（1）修复 `throws()` 第 281–283 行遇到嵌套 `Branch`/`Switch` 提前停止下探导致漏报 `if (s.err != 0) { if (...) throw ... }` 的问题；（2）将第 98/137 行魔法数字 `13`/`14` 收口为共享命名常量（`policy/model.zx` 或局部具名常量），并在 `private_functions_test.zig` 补一条嵌套 `if` 触发 `prefer-loop-throw` 的单测。

- [x] **Track 571B（`DX-29`：`genz` 复合返回值跨字段经容器元素别名化 `State` 切片 soundness 修复）**
    - **OWNS**: `packages/genz/src/analysis/loop_copy/`, `packages/genz/src/analysis/uniqueness/function/transfer/`, `packages/genz/src/analysis/uniqueness/function/levels/`, `packages/genz/src/analysis/uniqueness/function/summary/`, `packages/genz/src/analysis/uniqueness/function/result/`, `packages/genz/src/analysis/uniqueness/function/updates/`, `packages/genz/src/analysis/uniqueness/replay/ordered/`, `packages/genz/src/analysis/uniqueness/memo/`, `packages/test/tests/ownership/returns_test.zig`, `packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig`
    - **动态计划调整（基于 `w571-stage1` 实测反馈）**：初版在 `call_held_slots.zx` 中基于路径不敏感 `out_held` 的 `overlaps()` + 上下文不敏感 `body.output` `.unique` 拦截，导致 `event.zx`/`body/step.zx`/`scan.zx` 等“分支 1 透传、分支 2 压栈并重置新槽位”的合法状态机出现 36 处假阳性。调整为第一性原理精确方案：
        1. 复用 `body.output`（`AtomicRows` `u8` 单元，既定 4-bit nibble 编码 `level_pair_radix = 16` 中低 3 位为 `Knowledge` `0..7`）的空闲 bit 3（`aliased_bit = 8`）作为精确的每函数每输出槽位返回自别名位；`decode.zx` 既有 `& 7` 掩码自动隔离全部普通 `Knowledge` 读端，`updates/cell.zx` 与 `updates/merge.zx` 单调 OR 保持 bit 3，`replay/ordered` 与 `memo` 对输出槽位采用 `output_level_modulus = 16` 零布局改动透传。
        2. `summary/outputs.zx`（及最小辅助）在 `count > 1` 时结合路径敏感且方向敏感的 `resultAliases`（含容器元素穿透）与返回表达式对被调 `body.output[callee][slot] & aliased_bit` 的传递检查，产出 `aliased: bool[]` 并令 `settlement_result.zx` 写入 `aliased_bit`（同时保持对应槽位 `Knowledge.None`），依托既有函数间不动点自动覆盖任意深度传递包装与零输入槽位局部构造（如 `make()`）。
        3. `transfer/call_held_slots.zx` 彻底删除路径不敏感 `overlaps()` 与 `!unique` 启发式，仅在 `count > 1` 且 `body.output[callee][slot]` 置有 `aliased_bit` 时（且在 `held.start == held.end` 之前检查，用 `expressions.extra[expressions.lhs[node]]` 取 `callee`）返回 `null`，100% 保留所有无别名透传函数的上下文敏感转移精度。
        4. `loop_copy/slot_origin.zx` 与 `call_return_aliased.zx` 补递归深度上限（`depth < 16`），保持 `UnaryOperator.Copy` 不入 `independent`、`Object`/`Tuple` 不入 `forwarded`（保证 `const c = copy(xs); return { a: c, b: [c] }` 与 `const f = { snap: [copy(xs)] }; return { a: f, b: f }` 同样完备）。
        5. 在 `returns_test.zig` 与 `dx46_capacity_exhaustiveness_test.zig` 覆盖直接/容器嵌套返回别名、`loop` 状态传递、传递包装 `outer(w) => enter(w)`、零输入局部构造 `make()` 及“单分支压栈+重置新槽、另一分支透传”的负例零误报测试。
        6. **二次实测反馈（`execution.pkg.yaml` + `smoke_stage1.py`）与两路并行收尾**：
            - **Track 571E-1（修复新检测器在 `execution.pkg.yaml` 中真实暴露的 7 处存量返回自别名 bug）**：修复 `advance.zx:120` 漏 `copy(applied.table.parallel_symbols)`、`signatures/advance.rx` `done: true` 顶层与 `table` 双返回、`solve/done_out.zx` `outcome` 与顶层 `tables`/`base_index` 双返回、`sorting/worker/initialize.zx` `bindings`/`prefix` 同变量双返回、`state/conversion/emit/enter.zx` 非 `Optional`/非聚合分支 `outer` 与 `body` 同返回、`collections/result/{model.zx,execute.rx}` 重复返回 `state` 与 `emit`、以及 `expressions/driver/{loop_guard/finalize_reply.zx,snapshot/owned_iter_cache.zx}` 重复返回同一 `ExpressionMap`。
            - **Track 571E-2（消除 `smoke_stage1.py` `+2.49s` 冗余扫描回退）**：移除 `levels/close.rx` 中被调用 6 次的重复 `guard_results.zx`、`transfer/build.zx` 改用 O(1) `outputAliased(body.output, body.index, slot)` 替代重复 `aliasedSlots(body)` 扫描，并在 `result_aliases.zx` 与 `output_aliases.zx` 中加入标量字段 spread O(1) 剥离、直返 `Reference`/`Call` O(1) 快路径与 O(N) 去重检测，消除 $O(\text{count}^2)$ 扫描。

- [x] **Track 571C（`DX-30` Phase 1：`packages/std/modules.json` `"bootstrap": true` 单一事实源 + `delivery/` 精准诊断）**
    - **OWNS**: `packages/std/modules.json`, `packages/compiler/build/standard.zig`, `packages/compiler/src/zx/modules/project/execution/delivery/`, `packages/compiler/src/zx/modules/project/load/`, `packages/compiler/src/zx/modules/project/interface/`, `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`
    - 在 `packages/std/modules.json` 为既有 17 个自举源码模块与 `std:bytes/scan` 添加 `"bootstrap": true` 声明；修改 `packages/compiler/build/standard.zig` 仅读取 `module.bootstrap` 组装 `bootstrap_modules`，彻底删除第 97–116 行硬编码 `if (std.mem.eql(...))` 白名单。
    - 检查 `packages/compiler/src/zx/modules/project/{interface,load,execution/delivery}/` 路由与诊断逻辑：当源码导入以 `"std:"` 开头且未在当前标准库源包/接口表注册的模块（或未入自举包的 `std:*` 源码模块）时，不再误落入 `InvalidLegacy` / `MissingLegacy` 报 `"external interfaces require a default function import"` 或 `"this module has no registered pure interfaces"`，而是报出清晰准确的模块诊断（标明为未知或当前模式不可用的标准库模块，保留既有真实 `.d.zx` 外部接口的报错契约不变）。
    - 在 `dx123_diagnostics_test.zig` 新增 `DX-30` 回归测试：覆盖正常导入 `std:bytes/scan`（`buildLineOffsets`）、导入不存在的 `std:nonexistent`（默认导入与具名解构导入均报精准模块诊断而非 `legacy` 误导文案）。
    - （注：`packages/genz/src/analysis/loop_copy/line_map.zx` 与 `render.zig` 切换复用 `std:bytes/scan` `buildLineOffsets` 留待本批晋升含 `std:bytes/scan` 的新 `stage0` `w571-stage3` 后于 Phase 2 完成。）

- [x] **Track 571D（`DX-31`：修复 `Debug` 模式下跨模块生成器 `type_only` 触发 `validateExtending` 假失败）**
    - **OWNS**: `packages/compiler/src/zx/analysis/analyzer/host/root.zig`, `packages/compiler/src/zx/analysis/analyzer/module/publish.zx`, `packages/compiler/src/zx/ir/canonical/validation/unit/type_only.zx`, `packages/test/tests/generators/cross_module_test.zig`
    - 核查 `host/root.zig:224-236`、`publish.zx:13,28,37-38` 与 `type_only.zx:11-18` 以及全部既有 `type_only` 负例单测：确保在 `Debug` 模式下分析跨模块生成器（`syntax.generator == true`，无主体 `root == null` 且保留 `input_type`/`output_type` 供 `registerGenModule` 使用）时，内部 IR 校验不因 `type_only` 要求 `input_type == 0 && output_type == 0` 而误报 `invalid ZX IR version, structure, types or bindings`（同时保持普通 `type_only` 模块与伪造 IR 校验严格不放宽）。
    - 确保 `packages/test` `test-generators`（含 `G1b-3`）在 `Debug` 与 `ReleaseSafe` 双模式下全部通过，并在 `cross_module_test.zig` 核对无断言放宽。

---

## 主控串行集成、验证与收口

- [x] **集成与针对性测试**：回收全部 4 条 Codex 轨道并立即销毁子会话；验证修改文件的 `zxc format --write` / `zxc lint`、`w571-stage1` 构建与 `compiler`/`cli` 单测、`test-dx123`、`test-dx46`、`test-private-functions`、`test-ownership-contracts`、`test-generators`（`Debug` 与 `ReleaseSafe` 双模式）、`test-generators-cursor` 全绿。
- [x] **三阶段不动点与全量收口**：执行冷态三阶段 `ReleaseSmall`（`-Dgenerated-partitions=4`）逐字节不动点（`w570-stage3 -> w571-stage1 -> w571-stage2 -> w571-stage3`），空闲隔离 3× `smoke_stage1.py`（`<= 12.0s / <= 1200 MB`），完整回归矩阵、`doc_examples_drift`、`test_repo_rules.py`、`unref == 0`、`REPO_RULES=PASS`、`AUDIT=PASS`。
- [x] **晋升 `w571-stage3` 并提交推送**：勾选 `DX-28`、`AR-12`、`DX-29`、`DX-31` `[x]`（`DX-30` Phase 1 落地并晋升含 `std:bytes/scan` 的 `w571-stage3`，Phase 2 紧随下波清零重复 `buildLineOffsets` 后勾选 `[x]`），写精简 `wave-571.md`，更新 `HANDOFF.md`，提交推送。
