# Wave 173 收口记录（Tier 1 · 纯 `100x` 冷态性能/ABI 波 · `Phase A2` 门面重型按值变体拆离与 TaggedUnion 收敛）

> 基线：`3429bd4c3`（Wave 172 / `S4-A2a`）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· `entries.zig` `.path =` 净变 **`+0`**（`value_block_register -1`、`execution_genz_heavy_facade +1`）· 零新特性混入、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（`Phase A2` `[x]`）

1. **Pilot 试点：`genz_emit_facade` 从 5.46 KB 扁平可选结构体转为紧凑 TaggedUnion 并淘汰 4 个无调用死操作（`packages/genz/src/analysis/facade/{emit_model.zx,emit.rx,emit_tagged/*}`）**：
    - 移除 zero-caller 的 4 个死操作（`Printer`、`PrinterSelection`、`GatewayStorage`、`GatewayEntrySource`），保留全部 13 个在用宿主/写入/分区操作；`TextBatch = { value?: u8[][] }` 与 `Host` 家族 `.wrap_out = true` 无缝兼容，零 Zig 调用侧改动。
    - `genz_emit_facade` 实测：`Input` **`5,464 B -> 984 B`（-82.0%）**、`Output` **`568 B -> 88 B`（-84.5%）**；`main` 入口生成 `.zig` 函数文件 **`3,836 -> 3,711`（-125 文件）**。
2. **Scale 全仓拆离：`execution_genz_facade` 4 大巨型按值变体迁移至 `execution_genz_heavy_facade` 与 `value_block_register` 合并（`packages/genz/src/analysis/facade/`、`packages/genz/src/analysis/functions/requests/facade/`、`packages/compiler/build/entries.zig`）**：
    - 将 `value_block_register` 并入 `requests_facade`（`entries.zig -1`，同步更新 `packages/genz/src/zx/value_call/locals.zig`）。
    - 将 `LowerParallel`（`5,128 / 3,512 B`）、`ExecuteTransform`（`4,272 / 1,192 B`）、`LowerLoop`（`4,240 / 3,000 B`）与 `ExecuteStatementTraversal`（`4,160 / 4,592 B`）四个 4–5 KB 重型变体移入独立 `execution_genz_heavy_facade`（`execution_heavy.rx` + `execution_heavy_{model,response}.zx` + `exec_heavy_tagged/*`；`entries.zig +1`，总入口数净变 `0`），并更新 `zx/iteration.zig`、`zx/expressions/evaluate.zig`、`zx/transform/execution.zig`、`zx/statements/traversal/host.zig` 4 处单行导入。
    - `execution_genz_facade` 其余 23 个轻量/中量操作请求/响应包体从 **`5,136 / 4,600 B`** 降至 **`2,840 / 2,864 B`（-44.7% / -37.7%）**（相对 Wave 162 重构前 `18.76 KB / 17.53 KB` 已累降 **~84.9% / ~83.7%**）。

## 2. 实测对比、测试与门禁结果

| 指标（`stage1` · 冷 `main.json` · 空 `/tmp` `out+cache` · `ReleaseSmall -Dgenerated-partitions=4`） |                   Wave 172 基线 | Wave 173 Pilot（`genz_emit_facade`） |                Wave 173 Full（`Phase A2`） |                                       变化 |
| --------------------------------------------------------------------------------------------------- | ------------------------------: | -----------------------------------: | -----------------------------------------: | -----------------------------------------: |
| `smoke_stage1.py` 墙钟 / `max_rss` / `bin`                                                          | `7.45s` / `561 MB` / `12.50 MB` |      `7.25s` / `563 MB` / `12.50 MB` |        **`7.22s`** / `562 MB` / `12.50 MB` |                     **`-0.23s`**（`PASS`） |
| `ZXC_PROFILE=1` 冷墙钟 / CPU (`user`) / Retired Insns                                               |  `7.44s` / `32.80s` / `484.35B` |                                    — | **`7.21s`** / **`31.55s`** / **`463.95B`** | **`-0.23s` / `-1.25s` / `-20.4B (-4.2%)`** |
| `genz_emit_facade` `Input` / `Output` (`@sizeOf`)                                                   |             `5,464 B` / `568 B` |                     `984 B` / `88 B` |                       **`984 B` / `88 B`** |                    **`-82.0%` / `-84.5%`** |
| `execution_genz_facade` `Input` / `Output` (`@sizeOf`)                                              |           `5,136 B` / `4,600 B` |                `5,136 B` / `4,600 B` |                  **`2,840 B` / `2,864 B`** |                    **`-44.7%` / `-37.7%`** |
| `main` 生成函数文件数                                                                               |                         `3,836` |                              `3,711` |                                **`3,711`** |                                 **`-125`** |

- **Tier 1 测试矩阵**：`packages/compiler` `zig build test` 及 `packages/test` `test-slice-views`、`test-midend-opt`、`test-type-validation`、`test-standard-json`、`test-recursive-types`、`test-tagged-union`、`test-contracts` — 全部 PASS。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG +14/-8 NET=+6`、`entries=+0`、`EFF_RX_ZX +20`、`unref=0`、`micro_wrap=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**。
