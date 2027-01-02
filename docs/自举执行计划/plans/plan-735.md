# Plan 735 — `DX-144` + `AR-25` + `AR-26` + `-Dgenerated-partitions=4` 基线评估

## 1. 目标与前置依赖核查

- **任务来源**：[docs/todos_self_hosted.md](../../todos_self_hosted.md) 及 23:03 [行为健康诊断](../../behavior_health_diagnosis.md)
    - `DX-144`（保真非 OOM 内部错误传播）：修正 `packages/genz/src/zx/render.zig`（`InlineJob` 与 `mapFacadeError`）及 `packages/compiler/src/backends/zig/output.zig:146` 把任意非溢出内部错误静默塌缩为 `error.OutOfMemory` 的诊断盲区，并补齐单元测试。
    - `AR-25`（合并存量 `13` 份内部纯转发 `.zx`）：清理 `cli`、`compiler`、`genz` 内部检出的 13 份纯转发封装 `.zx` 并联调各自调用方/Barrel，实现全仓 `error[micro-wrapper] == 0`。
    - `AR-26`（细化 `<Call module="...">` 豁免并清理 24 份 `<Call fn="...">` 单调用假编排 RX）：在 `packages/lint/src/policy/rx_check.zx` 中仅对直接调用 `.zx` 函数的单 `<Call fn="...">` 触发 `hint[fake-rx]`（豁免 RX-to-RX 子编排 `<Call module="...">`），同步改造全部 24 份 `<Call fn="...">` 文件，实现全仓 `hint[fake-rx] == 0`。
    - `-Dgenerated-partitions=4` 例行 `stage1` 评估：在默认 `8 GiB` 内存护栏下实测 4 分区 `ReleaseSmall` 自举编译、空闲 `smoke_stage1.py`（`--profile release-small-part4`）与 `--report-unreferenced`。
- **共享辅助归属清单（`AR-31`）**：
    - 3 轨 `--owns` 完全互斥，无新增跨轨共享辅助函数。

## 2. 严格互斥并发轨道（3 轨 `Gemini Hydrogen (High)`，`Workspace="inherit"`）

### Track A — `DX-144` (保真非 OOM 内部错误传播)

- **`--owns`**：
    - `packages/genz/src/zx/render.zig`
    - `packages/compiler/src/backends/zig/output.zig`
- **待办清单**：
    - [x] 在 `packages/genz/src/zx/render.zig` 增加 `FacadeErrorKind` / `classifyFacadeError`，使 `mapFacadeError` 对非 OOM 非溢出内部错误 panic 保真报错，`InlineJob` 改用 `atomic.Value(u16)` 保存 `@intFromError(err)` 并补单元测试。
    - [x] 在 `packages/compiler/src/backends/zig/output.zig:146` 复用 `Mirror.generationFailure(err)` 保真非 OOM 内部错误并补单元测试；运行 `zig ast-check`。

### Track B — `AR-25` (清理全仓 13 份内部纯转发 `.zx`)

- **`--owns`**：
    - `packages/cli/src/package/manifest/input/{parse_text,ops}.zx` 及调用方
    - `packages/compiler/src/rx/analysis/context/firewall/{map_capability,owner_scope,leaf_caps}.zx`
    - `packages/compiler/src/zx/analysis/semantic/merging/{nominal,append_step}.zx` 及相关调用方
    - `packages/compiler/src/zx/modules/semantic_cache/fingerprint/` 内 `columns/text.zx` 及调用方
    - `packages/genz/src/analysis/bounds/key.zx` 及调用方
    - `packages/genz/src/analysis/collections/update/{check_bounds,select}.zx`、`evaluate.rx` 及调用方
    - `packages/genz/src/analysis/construction/origin/name.zx` 及调用方
    - `packages/genz/src/analysis/iteration/fields/capacity/{resolve_value,append,bound}.zx`
    - `packages/genz/src/analysis/lower_state/emit/{read_projections,index}.zx` 及调用方（含 `state/conversion/{convert,prepare/finish,emit/{execute,index,with_operands}}.zx/.rx`、`state/entry/emit/row.rx`、`state/elements/execute.rx`、`collections/pop/execute.rx`）
    - `packages/genz/src/analysis/lower_state/expression_map/{get,put,index}.zx` 及调用方（含 `expressions/driver/{loop_guard/apply_represented_cache,plan/apply_cache_put,guards/enter_regular,guards/exit}.zx` 与 `functions/body/execute/driver/build_converted_map.zx`）
    - `packages/cli/src/package/manifest/write/index.zx`（消除 `init/render.rx` 存量桶绕过）
    - `packages/genz/src/analysis/uniqueness/{memo/table/touch,memo/encoding/replay_key,memo/encoding/find,memo/encoding/cold/find,flow/solve/memo_lookup}.zx`
- **待办清单**：
    - [x] 全仓核对 13 份纯转发文件的所有引用，内联并删去冗壳、`format` 与 `lint` 零报错。

### Track C — `AR-26` (细化 `<Call module="...">` 豁免并清零 24 份 `<Call fn="...">` 假编排 RX)

- **`--owns`**：
    - `packages/lint/src/policy/rx_check.zx`
    - `packages/test/tests/semantic_lint/policy_test.ts`
    - 14 份纯透传与 10 份轻塑形单 `<Call fn="...">` `.rx` 及各自唯一调用方/同伴 `.zx`（均不与 Track B 文件交叉）。
- **待办清单**：
    - [x] 在 `rx_check.zx` 区分 `<Call fn="...">` 与 `<Call module="...">`，在 `policy_test.ts` 补齐正反用例。
    - [x] 将 14 份纯透传单 `<Call fn>` `.rx` 改为 `<Module fn="..." />` 或内联，将 10 份塑形单 `<Call fn>` `.rx` 收拢入同伴 `.zx` 后改 `<Module fn="..." />` 或直接调用（含将 `apply.rx`/`step_defaults.rx` 直接收敛为 `.zx` 调用，消除孤立导出），全仓 `hint[fake-rx] == 0`。

## 3. 串联验证与交付

- [x] 清理全部子代理后串行验证 `packages/compiler` 单测、根 `zig build`、`packages/cli` 单测、`test-semantic-lint` / `test-ergonomics` / `test-ownership-contracts`，以及全仓 `zxc lint` 零 `micro-wrapper` 与 `fake-rx`。
- [x] 默认 `8 GiB` 下验证 `-Dgenerated-partitions=4` `ReleaseSmall` `stage1`（19s / 17.98MB；因 `release-small-part` 仅存过期 `w664` 基线改用同口径 `release-small-mono` 验收）与 `--report-unreferenced`（`unref == 0`）。
- [x] 通过 `check_repo_rules.py` 与 `audit_wave.py --wave-gate`，勾选 `todos_self_hosted.md`（`DX-144`, `AR-25`, `AR-26`）与本计划，写 `wave-735.md` 与 `HANDOFF.md`，提交并推送 `origin/master`。
