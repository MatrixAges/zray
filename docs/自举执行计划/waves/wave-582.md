# Wave 582: 完成 `BT-2` AI 友好代码图谱查询（`zxc map`/`show`）与编译器自观测 CLI（`--self-profile` / `profile --static`）

**结论**：完成 `BT-2`（`--diagnosis-gate`，零新语法、免重编 `stage0`）：在 `"std:cli"` 命令树注册 `zxc map`/`show`/`profile` 及 `check|build --self-profile[-json]`，纯 ZX/RX 落地模块图谱扫描、反向调用点定位、静态 Zig 剖析与基线回退判定，薄 Zig 仅承担命令分发与阶段计时/RSS 采样。

- **指标**：`PROD_ZIG=+197/-0`（单文件最大 `+48`，`CAP<=50`）、`SEED_NET=+0`、`EFF_RX_ZX=+1050`（`+1758/-6`，23 新 `.zx`/`.rx` 文件）、`unref=0f/0e`、`AUDIT=PASS PLAN=OK GATE=diagnosis`、`REPO_RULES=PASS`。
- **图谱与反查**：新增纯 ZX/RX `packages/cli/src/cli/inspect/{map,show}.rx` 及词法/签名/依赖/引用/调用点辅助，输出模块规范路径、类型签名、`std:*` effect 行、`<State>` 边界、直接依赖与 `--callers` 1-based 行列号（文本与 `--json`）。
- **静态剖析与自观测**：新增纯 ZX `packages/cli/src/cli/profile/`（扫描生成 Zig 中 `fromSlice(..., 0)`、`duplicate`、循环堆分配与越界检查，`--compare` 严格解析基线 JSON 并在回退时返回非零退出码），`check`/`build` 经 `--self-profile[-json]` 在 stderr 输出各阶段墙钟耗时、缓存命中与峰值 RSS。
- **验证**：`packages/cli` 构建与单测、`test-semantic-lint`（含 `inspect_profile_test.ts` 6/6 与 `cli_help_test.ts` 20 命令全对齐 5 语 CLI 文档）、`doc_examples_drift_test.ts`、`pnpm run test:rules` (53/53)、`pnpm run format:check`、`check_repo_rules.py` 与 `audit_wave.py` 全绿；计划 [plan-582.md](../plans/plan-582.md)，pinned `stage0` 见 [HANDOFF.md](../HANDOFF.md)。
