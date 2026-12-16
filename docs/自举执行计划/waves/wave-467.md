# Wave 467: EU-3a — 引导期标准 `pkg.yaml` 加载器与新 `stage0` 晋升

**结论**：为 `zxc-bootstrap` 与未引用检查器接入零外部依赖的标准 `pkg.yaml` 加载器（兼容 `.json` 双轨过渡至 `EU-4`），补齐目录扫描排除缓存目录与 `cli` 遗留 19 项未引用死代码清理，完成三阶段冷自编译不动点并晋升 `w467-stage3` 为新 `stage0`。

- **Stage0**: `.zig-cache/verification-tmp/w467-stage3/bin/zxc-bootstrap`（`12.81 MB` / `13,431,536 B`，SHA-256 `41b742a1bf76815e6687c79a2c39b4e855455e251cf61c11c341a75d1f51e75c`，`stage2 == stage3` 逐字节一致）
- **Smoke / Perf**: `STAGE1_SMOKE=PASS`（`wall=9.99s`、`max_rss=333MB`、`bin=12.81MB`，与 `w454` `9.9s`/`335MB` 持平）；`packages/cli` 构建 `18,990,192 B`（`+0 B`）
- **Verify**: `manifest_loader` 单元测试 `5/5`、标准 `pkg.yaml` 端到端生成与未引用零告警、`verify_tier1.py` `12/12`（`493.7s`）、`cli` 测试、`npm run test:rules` `49/49`、`REPO_RULES=PASS`（`unref=0`）、`AUDIT=PASS`

## 核心改动

- **标准 `pkg.yaml` 加载器（[manifest_loader.zig](../../../packages/compiler/build/manifest_loader.zig)、[generate_parser.zig](../../../packages/compiler/build/generate_parser.zig)、[report_unreferenced.zig](../../../packages/compiler/build/report_unreferenced.zig)）**：无 C 依赖解析阻塞/流式 YAML、`exports`/`entry`/`workspace.packages`/`dependencies`（含 `workspace:./...`、`workspace:../...`、`workspace:*`）与 `native_interfaces`（`namespace: ["$zray"]` 映射成员解析），严格拦截私有字段并支持 `.pkg.yaml`/`.json` 双格式未引用发现。
- **目录扫描过滤缓存与构建产物（[collect_parent.zx](../../../packages/compiler/src/inputs/collection/directory/collect_parent.zx)）**：跳过 `.zig-cache`、`zig-out`、`.zxc`、`.git`、`node_modules`，保障以包根目录直扫的安全性。
- **清理 `cli` 遗留未引用模块（`packages/cli/src/**`）**：删除 `EU-2` 入口收敛后残留的 `12` 个不可达文件及 `8` 个无引用导出，未引用检查归零。
- **Diff**: 19 changed（1 new `.zig` + 2 modified `.zig` + 4 modified `.zx` + 12 deleted `.zx`/`.rx` + 本波文档），零 `--serve` 或 worktree 残留。
