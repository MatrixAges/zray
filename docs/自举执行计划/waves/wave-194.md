# Wave 194 收口记录（Tier 1 · `Stage 4A` / `S4-A2b` 收口：循环独占字符串拼接融合 + `zxc check`/`lint --warn-loop-copy` 诊断）

> 基线：`04e9be312`（Wave 193 / `100x`）· 固定 `stage0`：`.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap` · **完成 `Stage 4A`（`S4-A2b`）全量交付与 `[x]` 勾选** · 零新增四类越界、零 `RawCode`、零 `@ptrCast`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波代码与文档改动

1. **轨道 1（`packages/genz`：循环独占状态字符串追加融合 `s.acc = \`${s.acc}${piece}\``→`ZxSlice(u8)`+`zxReserveExclusive` 原地扩容）**：
    - 新增 [string_append.zig](../../../packages/genz/src/zx/string_append.zig)：识别循环 `Scope` 内线性独占 `Object` 更新链上的自前缀模板追加（忽略空前导字面量，支持多段与整数/浮/布插值），严格检查其余绑定与分支无别名/逃逸（防 `const snap = s.acc` 别名失效）；通过结构化 `genz` AST (`node.Storage`) 发射 `ZxSlice(u8)` + `zxReserveExclusive` 与按倍增扩容 `@memcpy` 原地拼接，并在 [types.zig](../../../packages/genz/src/zx/types.zig) `TypeDefinitions.build` 中为无 `List(T)` 的模块补发结构化声明。
    - 集成至 [lower.zig](../../../packages/genz/src/zx/lower.zig)、[iteration.zig](../../../packages/genz/src/zx/iteration.zig) 与 [evaluate.zig](../../../packages/genz/src/zx/expressions/evaluate.zig)。
2. **轨道 2（`packages/genz` + `packages/compiler` + `packages/cli`：静态循环退化拷贝诊断 `zxc check` / `--warn-loop-copy`）**：
    - 新增 [loop_copy.zig](../../../packages/genz/src/zx/loop_copy.zig) 并经 [render.zig](../../../packages/genz/src/zx/render.zig) 与 [compiler/root.zig](../../../packages/compiler/src/root.zig) 导出：复用 `FunctionAnalysis.createRemembered` 与 `Uniqueness.Plan` (`transfers` / `slot_first` / `flags`)，遍历入口与全部函数 `ControlBody` 块树，报告在 `Iteration` 中退化为每次深拷贝的集合操作（`push`/`concat`/`pop`/`splice`/`sort`/`reverse`/`update`/`filter`/`map`）与被别名拒绝融合的自前缀字符串追加 `warning[perf-loop-copy]`（含行列号及借用/别名见证变量名与定义行号）。
    - 在 [packages/cli/src/arguments/](../../../packages/cli/src/arguments/)（`command.zx`/`const.zx`/`initial.zx`/`lint_options.zx`/`model.zx`/`options.zx`/`scan.zx`/`valid.zx`）新增 `zxc check` 子命令与 `--warn-loop-copy` 标志，新增 [cli/loop_copy.zig](../../../packages/cli/src/cli/loop_copy.zig) 并在 [main.zig](../../../packages/cli/src/main.zig) 中接入 `check` 与 `lint [--semantic] --warn-loop-copy`。
3. **测试与文档收口**：
    - 新增 [s4a2b_loop_string_copy_test.zig](../../../packages/test/tests/collections/s4a2b_loop_string_copy_test.zig) 并在 [packages/test/build.zig](../../../packages/test/build.zig) 注册独立运行的 `test-loop-string-copy`（覆写检查确认 `consolidate.zig` 存在 `All 0 tests passed` 静默特性，独立 `b.addTest` 确保 4/4 测试真实编译并运行）。
    - 勾选 [todos_diagnosis.md](../../todos_diagnosis.md) `S4-A2` 全部子项、`Stage 4A` 与总表 `4A` `[x]`（全文件零 `Wave`/`wave` 字样）。

## 2. 验证与端到端实测

1. **`w194-stage1` 冒烟红线**：
    - `packages/compiler` `zig build bootstrap-stage -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w192-stage2` — **PASS**；
    - `python3 scripts/smoke_stage1.py --bin .zig-cache/verification-tmp/w194-stage1/bin/zxc-bootstrap` — **`wall=6.05s max_rss=239MB bin=11.89MB`**，`STAGE1_SMOKE=PASS`（远低于 `<=1200MB / <=12s / <=13MB` 红线）。
2. **`test-loop-string-copy`（4/4 真实编译执行，含 CountingAllocator $O(N)$ 验证）**：
    - `packages/test`: `zig build -j2 -Doptimize=ReleaseSafe` & `-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w192-stage2 test-loop-string-copy` — **`All 4 tests passed.`**（10,000 次独占字符串追加 40,000B 总分配 `< 512 KiB`、分配次数 `< 64`；非空 `"start"` 多段整型插值结果 `"start:0:1:2:3:4"` 精确匹配；`const snap = s.acc` 禁用融合保持语义安全并触发 `warning[perf-loop-copy]`；独占 `push` 0 告警、共享 `push` 输出含 `'s.items'` 与 `'snap'` 见证行的 `warning[perf-loop-copy]`）。
3. **编译器与 CLI 全套回归 + CLI 端到端实测**：
    - `packages/compiler`: `zig build test` & `zig build test-rx -Dgenerated-partitions=0` — **PASS**；
    - `packages/cli`: `zig build` & `zig build test` — **PASS**；
    - `packages/cli/zig-out/bin/zxc` E2E (`CLI_E2E=PASS`)：
        - `zxc check excl.zx --warn-loop-copy`：`rc=0`，0 告警；
        - `zxc check shared.zx --warn-loop-copy`：`rc=0`，输出 `shared.zx:20:23: warning[perf-loop-copy]: list.push on 's.items' ... because 'snap' at line 19 borrows or aliases it across line 20`；
        - `zxc lint shared.zx --warn-loop-copy` 与 `zxc lint shared.zx --semantic --warn-loop-copy`：`rc=0`，均命中 `warning[perf-loop-copy]`；
        - `zxc check bad_type.zx --warn-loop-copy`：`rc=1`，输出 `type_mismatch` 诊断。
4. **合规门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve` — **`AUDIT=PASS`**；
    - `check_repo_rules.py --files --base HEAD --check-serve` — **`REPO_RULES=PASS`**。
