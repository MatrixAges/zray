# Wave 143 交接文档（HANDOFF）

## 1. 当前基线与执行模式

- **基线提交**：Wave 142（Tier 2 里程碑已全量验收并提交推送至 `master`）
- **验证档位**：**Wave 143 = Tier 1 常规快迭代波**（复用缓存 `stage1` + 30s 单 `main.json` 冒烟 + 改动包 `-Dgenerated-partitions=4` 回归；跳过清缓存 3 阶段自编译与 3 轮基准，下一 Tier 2 里程碑为 **Wave 147**）
- **调度模式**：`CODEX_DELEGATION=off`，按 [Swarm 编排指南](../../skills/swarm-orchestrator/SKILL.md) 使用 Antigravity 原生 `swarm`（3 个 `gemini-4-hydrogen-high` 执行者 + Coordinator 直接收口、验收、写文档与提交交棒；禁止调用 `skills/codex-executor/` 委托脚本，仅可运行 `AGENTS.md` 规定的 `audit_wave.py` 与 `relay_goal_session.py`）。
- **固定引导器（Stage 0）**：`.zig-cache/verification-tmp/wave142/stage2/bin/zxc-bootstrap`
    - SHA-256：`0478373f250a87c66e0f1518f05059c932dd99e49e500cf89d87fdda31b4ddef`
    - 已在 `.zig-cache/.cleanup-keep` 登记，Wave 143 复用，不得删除。
- **最近性能记录（Wave 142 交错冷 `main` 中位）**：墙钟 `4.69s`，CPU `16.59s`（`14.01u + 2.61s`），Max RSS `1,521,958,912 B`（`10,146` 输出文件，16-hex 短标识符哈希）；相对 Wave 138 提速 `-0.16s` 墙钟 / `-1.13s` CPU / `-181.8 MB` RSS。

---

## 2. 存量分布与硬门禁红线

全仓剩余非 seed 生产 `.zig` 共 **`387` 个文件 / `101,333` 行**：

| 包         | 非 seed 生产 `.zig`（文件 / 行） | 治理与迁移现状                                                                                                                                          |
| :--------- | -------------------------------: | :------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `compiler` |                 `131` / `46,716` | `<Store>` `67` 文件 / `269` 标签；重点大块仍在后端 Zig 生成、调度与语义子系统                                                                           |
| `std`      |                  `87` / `21,379` | `.d.zx` `23` 文件 / `190` 声明                                                                                                                          |
| `genz`     |                  `78` / `16,596` | `mutable_opaque=2`、`atomic_reads=8`、`void_non_setter=1`（禁止触碰 `packages/genz/src/analysis/uniqueness/atomic` 以外的未经计划改动；需确认目标边界） |
| `core`     |                   `35` / `6,879` | `opaque=1`（`AtomicRows`）                                                                                                                              |
| `cli`      |                   `34` / `6,816` | `<Store>` `29` 文件 / `108` 标签；`publish.zig` 导出名 BUG 已修                                                                                         |
| `dsl`      |                   `11` / `1,282` | 轻量待收敛                                                                                                                                              |
| `lint`     |                      `2` / `999` | 接近收口，高优先级可清零候选                                                                                                                            |
| `napi`     |                      `7` / `423` | 轻量绑定层                                                                                                                                              |
| `pkgs`     |                      `2` / `243` | 仅剩 2 文件，极高性价比整文件删除候选                                                                                                                   |

**Wave 143 必须满足的硬门禁**（`python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`）：

- `AUDIT=PASS POW=PASS`：`PROD_ZIG_NET <= -1,000`（或主攻核心大文件 `<= -1,800`）、`DEL_FILES >= 2`、`EFF_RX_ZX >= +1,500`、单保留 `.zig` 净增 `<= 50` 行、全部 `*_seed.zig` 净变 `<= 0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`unref=0`、`micro_wrap=0`、`serve_procs=0`。
- 始终设置 `export ZXC_RESIDENT_GENERATOR=0`；严禁出现 `Wave NNN` / `wave *` 于 Git commit title/body。

---

## 3. Wave 143 优先切片建议（Swarm 3 Worker 正交划分）

建议按独立目录与包边界正交拆给 3 名 `gemini-4-hydrogen-high` worker（`workspace="share"`）：

1. **Worker A — `cli` 剩余命令/构建工具链整文件迁出**（目标删文件 ≥ 3，净删 Zig ~600–900 行）：
    - 优先扫描 `packages/cli/src/cli/` 下尚余 34 个非 seed `.zig` 中可整文件迁移的独立命令/工具模块（排除已干净的 `publish.zig` 除非整模块彻底 RX/ZX 化），连同对应测试与 `zxc fmt/lint` 一并闭环。
2. **Worker B — `compiler` 中高密度独立子系统迁入 RX/ZX**（目标删文件 ≥ 3，净删 Zig ~900–1,400 行）：
    - 从 `packages/compiler/src/` 剩余 131 个非 seed `.zig` 中选取 1–2 个自包含子树（例如诊断/校验/后端发射或工具构建器模块），将编排、循环与状态迁入 RX `<Loop>`/`<Store>` + 纯 ZX，直接 `git rm` 对应 `.zig` 并收缩接口 `.d.zx`。
3. **Worker C — `pkgs` / `lint` / `dsl` 或 `genz` 轻量模块收口**（目标删文件 ≥ 3，净删 Zig ~400–800 行，兼顾 `EFF_RX_ZX` 净增与 `.d.zx` 消减）：
    - 清理 `packages/pkgs`（仅余 2 文件 / 243 行）、`packages/lint`（仅余 2 文件 / 999 行）或 `packages/genz` 非 `atomic` 独立模块，避免触碰 `packages/genz/src/analysis/uniqueness/atomic` 以保持 `Stage 1 == Stage 2` 快验稳定。
    - **重要提示**：修改 `compiler`/`genz`/`core` 前先抽检确认是否破坏 `zig build test`（`compiler`）和 `Stage 1` 30s 冒烟；每个 worker 退出前必须自跑 `zxc fmt --write` / `zxc lint` / `zig ast-check`。
