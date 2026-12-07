# Wave 172 收口记录（Tier 1 · 纯诊断新特性波 · `Stage 4A` `S4-A2a` 零拷贝 `array.slice` 与 UTF-8 边界校验 `string.slice`）

> 基线：`e63b42157`（Wave 171 / `S4-C3 std:json`）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新增 `mutable_opaque`、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（`Stage 4A` `S4-A2a` 子项 `[x]` + 补齐 `todos_diagnosis.md` `100x` 冷态门禁条目）

1. **错误效应与类型检查（`packages/core/src/error_effects/` + `packages/compiler/src/zx/`）**：
    - `core/error_effects/{const,materialize,expression/intrinsic}.zx` 新增 `InvalidUtf8Boundary`（位掩码 `512`）与按字母序归并编码；为 2 参 `CollectionKind.Slice` 移除 `OutOfMemory` 污染（`arr.slice(s, e)` 仅保留 `IndexOutOfBounds`，`str.slice(s, e)` 为 `IndexOutOfBounds | InvalidUtf8Boundary`，0 参克隆 `arr.slice()` 语义不变）。
    - `analyzer/expressions/calls/list/plan.zx`、`traversal/calls/target.zx` 与 `ir/canonical/expressions/rules/operation.zx` 放行 `string.slice(u64, u64)` 与 `T[].slice(u64, u64)` 并保持非 0/2 参 `slice` 错误诊断。
    - `ownership/runtime/execute/collections.zx` 为 2 参 `Slice` 目标补充 `Kind.List` 保护与 `Borrowed` 传递。
2. **唯一性/状态别名保护与 `genz` 零拷贝直降（`packages/genz/src/analysis/`）**：
    - `uniqueness/flow/body/collection.zx` 与 `uniqueness/function/levels/visit/collection.zx` 为 2 参 `Slice` 建立 `buffer_slot` 别名回传并将切片结果标记为共享（`Knowledge.None`），使原数组后续 `push` 或切片后续 `push` 均安全触发 COW，不破坏共享切片窗口。
    - `state/shared.zx` 补充 `Kind.List` 前置判断；`state/grown_table.zx` 对只读 2 参切片跳过不必要增长标记。
    - 新增 `packages/genz/src/analysis/collections/slice/{model,initialize,bounds,ranges,continuation,boundary,result,publish}.zx` 与 `build.rx`，以及 `collections/workflow/{is_text.zx,slice_view.rx}`（由 `workflow/operation.rx`、`target_result.rx`、`argument_request.zx`、`finish_operation.rx` 接入，保持既有 `RowEmission` 无侵入）：生成边界校验、`usize` 转换、仅 2 指令等价 UTF-8 续字节判断（`byte >= 128 && byte < 192`，即 `(b & 0xc0) == 0x80`）与零分配 `items[begin..finish]`（受控表征下 `fromSlice(..., 0)` 即 `cap == 0`，`uses_allocator: false`）。
3. **测试与清单补充**：
    - 新增 `packages/test/tests/ir/s4a2_slice_test.zig`（挂载至 `test-midend-opt`）与 `packages/test/build/slice_views.zig` + `packages/test/tests/language/types/slice_views/{compile.zig,execution_test.zig,fixtures/{zero_copy,main}.zx}`（`test-slice-views`），验证 `std.testing.failing_allocator` 零分配切片指针共享、UTF-8 合法/非法边界、空切片、`IndexOutOfBounds` 与 COW 隔离。
    - 按 [docs/behavior_health_diagnosis.md](../../behavior_health_diagnosis.md)（`2026-12-07 14:22`）纠偏指令，在 [docs/todos_diagnosis.md](../../todos_diagnosis.md) 显式补齐 `Phase A2` / `Phase B2` / `Phase C1+C2` `100x` 冷态架构升级前置门禁项（未写任何 `Wave` 编号）。

## 2. 验证、性能与门禁结果

- **`stage1` 增量构建与 `smoke_stage1.py`**：
    - `stage1`：`wall = 7.45s`，`max_rss = 561 MB`，`bin = 12.50 MB` — **`STAGE1_SMOKE=PASS`**。
- **Tier 1 测试矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `packages/compiler`: `zig build test` — PASS。
    - `packages/test`: `test-slice-views`（`slice-views-source` + `slice-views-library`，含 `failing_allocator` 零分配校验）、`test-midend-opt`（含 `s4a2_slice_test.zig`）、`test-type-validation`、`test-standard-json`、`test-recursive-types`、`test-tagged-union`、`test-contracts` — 全部 PASS。
    - `zxc lint` 全部修改/新增 `.zx`/`.rx` 文件与 `zig ast-check` 全部新增 `.zig` 文件 — exit 0。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +0/-0`、`EFF_RX_ZX +149`、`unref=0`、`micro_wrap=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**；活跃 Swarm worker=0、零 `[PROBE]` 残留。
