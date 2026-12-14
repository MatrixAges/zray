# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w397-stage3/bin/zxc-bootstrap` (`12.99 MB`, `13,620,416 B`, `Segment __TEXT=13,414,554 B`)
- **SHA-256**: `5fc524b1b250ae62a2e2f2b966bee4297d955fe1b15e5980f22b7882718ceb4b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-398.md](waves/wave-398.md)：完成 `H-L1`（拆清 `lint` 2 文件与 `compiler` 非 hardware 7 文件，全仓超 360 行非 `.d.zx` `.zx` 文件由 30 降至 **21**，`lint` 清零，全部 21 个改动/新增文件 `≤ 338L` 通过无 `--max-lines` `zxc lint --no-comments`）；`smoke=8.80s/280MB/12.99MB`（`__TEXT=13,414,554 B` 零增长）、`Tier 1 12/12`、`test-state-runtime 21/21`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **H-L2→H-L4（清零剩余 21 个超 360 行 `.zx` 文件并封口门禁，见 [zx_code_hygiene_retire_b_comments_lines_plan.md](../../zx_code_hygiene_retire_b_comments_lines_plan.md) §5）**：
    - `H-L2`：`compiler/src/backends/hardware/construction/` 4 文件（`expr.zx` 1072L、`block.zx` 898L、`simplify.zx` 605L、`binary.zx` 533L）。
    - `H-L3`：`genz/src/analysis/store/epoch/` 7 文件 + `refs/ensure.zx` + `lifecycle/initialize_item.zx` + `tasks/parallel/execute/model.zx`（`genz` 非 json_codec）。
    - `H-L4`：`genz/src/analysis/host/json_codec/decode/` 6 文件 + 在 `scripts/check_repo_rules.py` 启用核心包非 `.d.zx` `.zx ≤ 360` 行硬门禁并勾选 `[x] H-L` / `[x] H-clean`。
2. **S2-rev（紧接 `H-clean`，早于 `S4/S5/S6`，严格分两波完成）**：
    - **第一波**：编译器支持 `export declare capability` Effect Module 直调、放开普通 ZX 辅助模块与 `if`/`loop` 内调用、`<Provider>` 按 effect 行静态单态化，补正反例与 E2E 并同步恢复 `calc.zx`/`boot_cold` E2E 基线后 Tier 2 晋升 `stage0`。
    - **第二波**：全仓迁移并删除无参能力 `use*` hooks，同时梳理精简 `S3` 新增冗余 `.zig`，再次 Tier 2 晋升 `stage0`。
3. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
