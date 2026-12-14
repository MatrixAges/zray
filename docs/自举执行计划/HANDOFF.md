# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w397-stage3/bin/zxc-bootstrap` (`12.99 MB`, `13,620,416 B`, `Segment __TEXT=13,414,554 B`)
- **SHA-256**: `5fc524b1b250ae62a2e2f2b966bee4297d955fe1b15e5980f22b7882718ceb4b`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-402.md](waves/wave-402.md)：完成 `H-L4` 并正式收口 `[x] H-L` 与 `[x] H-clean`——提取 6 个 `json_codec/decode/` 共享 AST 辅助并将最后 7 个超 360 行 `.zx` 文件全部拆分到 `≤ 352L`，启用 `scripts/check_repo_rules.py` 核心包非 `.d.zx` `.zx <= 360` 行硬门禁；全仓 7 核心包默认 `zxc lint --no-comments`（无 `--max-lines`）`exit=0`、`bootstrap-stage Segment __TEXT=13,406,570 B`（`8.39s/277MB/12.99MB`）、`test-json-enum`/`test-json-integer` PASS、`Tier 1 12/12 PASS (416.1s)`、`4 manifest ownership total=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **S2-rev（紧接 `[x] H-clean`，早于 `S4/S5/S6`，严格分两波完成，见 [zx_state_hooks_plan.md](../../zx_state_hooks_plan.md) §15.3）**：
    - **第一波（编译器直调 + 双形态窗口 + Tier 2 晋升 `stage0`）**：支持直接 `import fs from "std:fs"` / `import { readFile } from "std:fs"` 调用 `export declare capability` 操作（复用 `io`/`process` 分发与 effect 行推导），放开普通导出 ZX 辅助模块与 `if`/`loop` 内调用并传播 effect 行（`reducer`/`selector`/`updater`/私有纯函数仍硬报错），`<Provider capability=… with=…>` 按 effect 行静态单态化替换；本波保留 `packages/std` 现有 `useFs` 等 hooks、不改自举源码，补齐 `packages/test/tests/state/` 正反例与 E2E（并恢复 `calc.zx`/`boot_cold` E2E 基线）后 Tier 2 晋升新 `stage0`。
    - **第二波（全仓迁移 + 移除无参能力 hooks + 精简 `S3` `.zig` + Tier 2 晋升 `stage0`）**：基于新 `stage0` 将 `cli`/`compiler`/`genz`/`test` 迁移为直调 Effect Module，删除 `packages/std/interfaces/**` 中无参能力 `use*` hooks（保留 `useRequest`/`useSignal`/`useDeadline`），梳理精简 `S3` 冗余 `.zig`，全绿后再次 Tier 2 晋升 `stage0` 并勾选 `[x] S2-rev`。
2. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
