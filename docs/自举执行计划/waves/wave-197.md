# Wave 197 收口记录（Tier 1 · `Stage 4D` / `S4-D4` Part 1：`ZxMap`/`ZxSet` 分片根保护、`.slice()` 零拷贝狗食、`genz` 跨模块 `Map`/`Set` 内联修复与 `w197-stage2` 晋升）

> 基线：`a26b68a9b`（Wave 196 / `Stage 4B` 收口）· 新晋 `stage0`：`.zig-cache/verification-tmp/w197-stage2/bin/zxc-bootstrap`（自 `w197-stage1` 自举、`ir_version=39`、`Map`/`Set` 完备）· **`S4-D4` 保持 `[ ]`（留待下波 `Map`/`Set` 狗食 + Tier 2 三阶段里程碑验收后勾 `[x]`）** · 零新增四类越界、零 `RawCode`、零 `@ptrCast`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波代码与文档改动

1. **轨道 1（`packages/compiler`：`ZxMap`/`ZxSet` 共享分片根与零拷贝 `.slice()` 自举狗食）**：
    - [root_scope.zx](../../../packages/compiler/src/backends/zig/output/type_shards/root_scope.zx)：在分片类型根种子 `seeds` 中补充 `"ZxMap"` 与 `"ZxSet"`，避免跨文件类型分片按命名空间剪枝或重建时遗漏运行时映射/集合容器辅助定义。
    - `packages/compiler/src/zx/analysis/` 9 处边界已证实的 `.splice(..., [])[1]` 替换为零拷贝 `.slice(start, end)`（`analyzer/source/literal.zx`、`binding_path/match.zx`、`semantic/resolving/operations/fields.zx`、`semantic/resolving/finish.zx`、`semantic/resolving/tagged_union.zx`、`analyzer/statements/blocks/finish.zx`、`analyzer/statements/traversal/unwind.zx`、`analyzer/statements/scopes/finish.zx`、`analyzer/statements/pending/restore.zx`）。
2. **轨道 2（`packages/genz/src/analysis/` & `packages/test`：跨模块 `Map`/`Set` 内联复制与状态键修复）**：
    - [copy.zx](../../../packages/genz/src/analysis/inline/expression/copy.zx)：在 `sequence_kind` 映射表补全 `ExpressionKind.Map => SequenceKind.Map`。此前内联重写函数体内的 `#{...}` / `Map.empty()` / `Set.empty()` 时因遗漏该分支，落入兜底 `copyComposite -> copyObject` 把 `ExpressionKind.Map` 破坏成带 `Map`/`Set` 类型的 `ExpressionKind.Object`，并在后续 `object_input.zx` 中触发 `IndexOutOfBounds`（经 `publication.failure` 转为 `OutOfMemory`）。
    - [material.zx](../../../packages/genz/src/analysis/state/material.zx)：状态键内容摘要补全 `Kind.Set`（依赖 `first`）与 `Kind.Map`（依次依赖 `first` 与 `second`），并与 `in.chosen` 保持一致的 `needed > current.keys.length` 前向引用保护。
    - [eligible_input.zx](../../../packages/genz/src/analysis/state/borrowing/eligible_input.zx)：补全 `Kind.Map || Kind.Set => 6` 字宽估计（与 [select.zx](../../../packages/genz/src/analysis/state/borrowing/select.zx) 对齐）。
    - [s4b1_map_set_test.zig](../../../packages/test/tests/collections/s4b1_map_set_test.zig)：新增 Test 10（`compiler.compileProject` 多模块跨文件传递并更新 `Map<string, u64>` 与 `Set<u64>`，生成 Zig AST 校验并执行 `executeIn` 验证值语义与集合大小）。

## 2. 验证与端到端实测

1. **两级 Bootstrap 晋升与冒烟红线（`smoke_stage1.py`）**：
    - `packages/compiler` `zig build bootstrap-stage -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w192-stage2` 产出 **`w197-stage1`**：`wall=8.08s max_rss=226MB bin=12.00MB`（`STAGE1_SMOKE=PASS`）；
    - 以 `w197-stage1` 自编 `bootstrap-stage` 产出 **`w197-stage2`**：`wall=6.01s max_rss=232MB bin=12.00MB`（`STAGE1_SMOKE=PASS`）；
    - 已清理临时目录 `w197-stage1`，保留 `.zig-cache/verification-tmp/w197-stage2` 作为后续波次 `-Dstage0`。
2. **Tier 1 全套验证（全部使用 `w197-stage2`）**：
    - `packages/test`（`test-map-set` + `test-slice-views`）：**`32/32 steps succeeded; 16/16 tests passed`**（`test-map-set` **`10/10`** 含多模块 Test 10、`test-slice-views` **`3/3`**）；
    - `packages/compiler`：`zig build test`（**`28/28 steps; 380/380 tests passed`**：`test` `39/39`、`zx-frontend-tests` `320/320`、`zx-integration-tests` `21/21`）与 `zig build test-rx -Dgenerated-partitions=0`（**`21/21 steps; 39/39 tests passed`**）— **PASS**；
    - `packages/cli`：`zig build`（**`69/69 steps succeeded`**）与 `zig build test`（**`99/99 steps; 35/35 tests passed`**）— **PASS**；
    - CLI 多模块实测（`./packages/cli/zig-out/bin/zxc` 覆盖 `Map<u64, u64>`、单字段 `{ seen: Set<u64> }`、`Set<string>` 及多调用非内联 `Set<u64>` 四类多模块用例）— **`ALL_BISECT_CASES=PASS`**。
3. **合规门禁**：
    - `git diff --check`、零 `[PROBE]` 残留、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`）、`check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）。
