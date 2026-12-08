# Wave 196 收口记录（Tier 1 · `Stage 4B` / `S4-B1` Part 2 收口：`#{...}` 字面量、`Map`/`Set` 唯一性原地更新与 `--warn-loop-copy`）

> 基线：`d8d9e7ec7`（Wave 195 / `S4-B1` Part 1）· 固定 `stage0`：`.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap` · **完成 `Stage 4B`（`S4-B1`）全量交付与 `[x]` 勾选** · 零新增四类越界、零 `RawCode`、零 `@ptrCast`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波代码与文档改动

1. **轨道 1（`packages/compiler/src/zx/{frontend,analysis/analyzer}`, `packages/compiler/src/rx/analysis`, `packages/lint`, `packages/core/src/ast.zig`：`#{...}` 映射字面量与格式器）**：
    - `lexer/{token_model,is_punctuation,punctuation_symbol}.zx` 与 [packages/lint/src/layout/](../../../packages/lint/src/layout/)（`const.zx`/`gap.zx`）：新增 `Symbol.Hash`（`#` 保持 1B 标点，`{`/`}` 复用 `OpenBrace`/`CloseBrace`），并强制 `#` 与 `{` 零间距排版（`#{}` / `#{ ... }`）。
    - `parser/expressions/`（`state/model.zx`, `grammar/{primary,start_map,resume,map,map_return,map_finish}.zx`, `grammar/step.zx`）、[packages/core/src/ast.zig](../../../packages/core/src/ast.zig)（`MapEntry` 与 `Expression.value.map`）、`frontend/{module_result.zig, parse.zig}`, `rx/analysis/`, `lint/src/syntax/`: 新增 `ExprKind.Map`，支持空 `#{}`、任意表达式键值与尾随逗号的 `#{ k0: v0, ... }` 解析及全 AST 消费端遍历。
    - `zx/analysis/analyzer/expressions/traversal/`（`dispatch.zx`, `map/{model,enter,next,resume,finish}.zx`）：`#{}` 严格要求 `Kind.Map` 上下文类型；非空 `#{...}` 支持上下文与无标注双重模式（无标注时由首对键值推导 `K, V`、经 `hashable_key.zx` 校验可哈希性并在类型 `delta` 构筑 `Kind.Map`）。
2. **轨道 2（`packages/genz`：`Map`/`Set` 唯一性原地更新、`#{...}` 发射、`delete` 共享哨兵修复与 `--warn-loop-copy`）**：
    - `packages/genz/src/analysis/uniqueness/`（`slots/{facts,list_type,path}.zx`, `function/demand/trace.zx`, `function/levels/visit/{resolve,reference,collection}.zx`, `function/prepare/operations.zx`, `function/plan/update_flags.zx`, `flow/body/{collection,step,writes,model,nested}.zx`, `order/{placement_prefilter,expression/collections}.zx`, `facts/workflow/basis.rx`）：为 `Kind.Map`/`Kind.Set` 接入 `buffer_slot` 独占流分析（`MapGet`/`MapHas`/`SetHas` 为读观察保持线性，仅 `MapSet`/`MapDelete`/`SetAdd`/`SetDelete` 需要写入并推导 `in_place` 标志；`ExpressionKind.Map` 非空设为 `Unique`）。
    - [map_runtime.zig](../../../packages/genz/src/zx/map_runtime.zig) 与 [evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig)：
        - 修复 `emitDeleteFn` 未命中快路径（`miss_block`）：当 `!exclusive` 时对返回副本清零 `out.cap = 0`，杜绝后续独占写误改已共享表；
        - 修复 `emitSetFn` 扩容 `new_cap` 与负载因子阈值 `(bcount * 3) / 4` 不同步导致的双倍重分配，消除扩容期冗余内存；
        - 将 `emitEmptyLiteral` 升级为 `emitMapLiteral`（空 `#{}` 零分配 `.{}`，非空 `#{...}` 以 `exclusive = true` 连续插入构造）；
        - 在 `emitOperation` 接入 `isExclusiveTarget(lowering.plan, id, op_val.target)` 实传静态推导 `exclusive` 位。
    - [loop_copy.zig](../../../packages/genz/src/zx/loop_copy.zig)：新增 `.map_set`/`.map_delete`/`.set_add`/`.set_delete` 退化拷贝检测，命中共享/借用冲突时发射含见证变量行号的 `warning[perf-loop-copy]`。
3. **测试与清单收口**：
    - 扩展 [s4b1_map_set_test.zig](../../../packages/test/tests/collections/s4b1_map_set_test.zig) 至 9 项端到端测试（Tests 6–9：`#{}`/`#{...}` 字面量与负向诊断、`CountingAllocator` 5,000 次独占 `Map`/`Set` 循环 `< 512 KiB` & `< 64` 次分配 + 0 告警、别名 COW + `delete` 未命中哨兵 `cap = 0` + `perf-loop-copy` 见证、Set `perf-loop-copy`）。
    - 在 [todos_diagnosis.md](../../todos_diagnosis.md) 勾选 `S4-B1` 与 `Stage 4B` 全项 `[x]`（零 `Wave`/`wave` 表达）；全仓仅余 `S4-D4` 待收口。

## 2. 验证与端到端实测

1. **`w196-stage1` 冒烟红线（最终源码重编实测）**：
    - `packages/compiler` `zig build bootstrap-stage -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w192-stage2` — **PASS**；
    - `python3 scripts/smoke_stage1.py --bin .zig-cache/verification-tmp/w196-stage1/bin/zxc-bootstrap` — **`wall=6.03s max_rss=235MB bin=12.00MB`**，`STAGE1_SMOKE=PASS`。
2. **`test-map-set`（9/9）& `test-loop-string-copy`（4/4）**：
    - `packages/test` `zig build -j2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w192-stage2 test-map-set test-loop-string-copy --summary all` — **`9/9 tests passed`**，`test-map-set` 与 `test-loop-string-copy` 全绿。
3. **编译器与 CLI 全套回归 + CLI E2E**：
    - `packages/compiler`: `zig build test`（`380/380`）与 `zig build test-rx -Dgenerated-partitions=0`（`39/39`）— **PASS**；
    - `packages/cli`: `zig build`（`69/69 steps`）与 `zig build test`（`35/35`）— **PASS**；
    - `packages/cli/zig-out/bin/zxc` E2E (`CLI_E2E_MAP=PASS`)：`zxc fmt --write` 零间距往返 `#{}`/`#{...}`、`zxc check --warn-loop-copy` 对独占 `Map` 循环输出 0 告警、对别名 `Map` 循环输出 `warning[perf-loop-copy]: map.set on` 与 `'snap'` 见证。
4. **合规门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve` — **`AUDIT=PASS`**；
    - `check_repo_rules.py --files --base HEAD --check-serve` — **`REPO_RULES=PASS`**。
