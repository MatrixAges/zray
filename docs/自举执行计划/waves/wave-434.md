# Wave 434: S6c-3 文档规则与门禁收口及全冷三阶段固定点晋升（w434-stage3）

**结论**：归档 [Store设计.md](../../archive/Store设计.md) 并全面对齐 `AGENTS.md`、设计文档、规则及审计门禁至现行 `State` 与 Hooks 规范，以全冷空缓存三阶段自编译达成比特完全一致的固定点 `w434-stage3` 晋升为新固定 `stage0`，完成 `calc.zx` 冷/暖/热端到端编译基准实测，勾选 `[x] S6` 与 `State 与 Hooks 重设计`。

- **Smoke**: `bin=12.77 MB`, `wall=9.65s`（Tier 1 复测 `9.90s`）, `max_rss=332MB`（`Segment __TEXT=13,185,137 B`）
- **Boot**: `boot_cold=85.07s / 1137.7 MiB`（`w434-stage3`, `13,390,592 B`, SHA-256 `f4e72ad0d52bcbd949892081bf13ef56edf61ca567d1b5f877106ec25ceafd56`, Stage 1/2/3 `84.28s` / `83.77s` / `85.07s` 比特一致）
- **Calc**: `cold=5.00s / 310.3 MiB`, `b1=4.19s / 311.5 MiB`, `warm=0.66s / 168.6 MiB`, `hot=10.8ms / 11.9 MiB`, `calc_bin=167,272 B`（stdout `42`）
- **Verify**: `Tier 2 PASS`（`STAGE1==STAGE2==STAGE3`, `Tier 1 12/12 645.1s`, `test-state 119/119`, `test-state-runtime 33/33`, `test-rx-text 91/91`, `test-rx-inference 128/128`, 四清单 `ownership total=0`, `test:rules 44/44`, `REPO_RULES=PASS`, `AUDIT=PASS`）

## 核心改动

- **文档、规则与门禁收口**：将 `docs/2026-10-05/Store设计.md` 归档至 `docs/archive/Store设计.md`，同步修订 `AGENTS.md`、`README.md`、`audit_wave.py`、`rules/*`、`packages/skills/rx/编码约定.md` 及 `rx_design_doc.md` / `zx_design_doc.md` / `自举执行计划/README.md`，勾选 `[x] S6`。
- **全冷三阶段晋升与端到端实测**：零缓存三阶段自编译 `w434-stage1`（`84.28s / 1,133.1 MiB`）→ `stage2`（`83.77s / 1,130.7 MiB`）→ `stage3`（`85.07s / 1,137.7 MiB`）SHA-256 全等；基于 `w434-stage3` 通过 Tier 1 `12/12` 与 `packages/test` 状态/推理全量套件，补齐 `calc.zx` 全工况与 `boot_cold` 基准。
- **清理与交接**：晋升 `w434-stage3` 至 `.cleanup-keep` 并移除 `w418-stage3` 及中间目录，更新 [HANDOFF.md](../HANDOFF.md) 指向 `GW-2`–`GW-4`。
- **Diff**：生产 `.zig` 与核心编译器 `.zx`/`.rx` `0` 改动；变更全部为文档、规则、归档与 `audit_wave.py` 注释对齐及 `.cleanup-keep`。
