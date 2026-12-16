# Wave 470: EU-3c-2 — 编译器四分区清单迁至标准 `pkg.yaml` 并收口 `[x] EU-3`

**结论**：将 [parser.zig](../../../packages/compiler/build/parser.zig) 构造的编译器四组引导清单（`main`/`execution`/`io`/`host`）全部迁至标准 `{set}.pkg.yaml`（零私有字段，仅留 `compat_main.json` 临时兼容 `packages/test` 至 `EU-4` 退役），全面替代并删除 [source_packages.zig](../../../packages/compiler/build/source_packages.zig) 的 11 条历史别名，打通三阶段不动点并晋升 `w470-stage3` 为新 `stage0`，正式勾选 `[x] EU-3`。

- **Stage0**: `.zig-cache/verification-tmp/w470-stage3/bin/zxc-bootstrap`（`12.81 MB` / `13,431,536 B`，SHA-256 `3c1554529180dc7f2597daf3a1b6ac3899e2bc94ddfbe0a704d4d76c6ab147d9`，`stage2 == stage3` 逐字节一致）
- **Smoke / Perf**: `STAGE1_SMOKE=PASS`（自动命中 `main.pkg.yaml`，`wall=10.04s`、`max_rss=334MB`、`bin=12.81MB`，与 `w467` `9.99s`/`333MB` 持平）
- **Verify**: `manifest_loader` 单元测试 `6/6`、`zxc lint --kind manifest main.pkg.yaml`、`verify_tier1.py` `12/12`（`495.6s`）、`test-function-effects`/`test-types-sharding`/资源套件、`npm run test:rules` `49/49`、`REPO_RULES=PASS`（`unref=0`）、`AUDIT=PASS`

## 核心改动

- **标准 `pkg.yaml` 编译器清单流水线（[parser.zig](../../../packages/compiler/build/parser.zig)、[bind_interfaces.zig](../../../packages/compiler/build/bind_interfaces.zig)、[manifest_loader.zig](../../../packages/compiler/build/manifest_loader.zig)）**：生成符合 `zxc lint` 规范的四组 `*.pkg.yaml`，`bind_interfaces` 同步重写生成的 `.d.zx` 前缀，`ownRoot` 支持从缓存子目录向上探测源码根，[smoke_stage1.py](../../../scripts/smoke_stage1.py) 优先发现最新 `main.pkg.yaml`。
- **清退 `source_packages.zig` 与 11 条别名（[source_graph/root.zig](../../../packages/compiler/build/source_graph/root.zig)、`compiler/src/**`、`genz/src/**`、`core/src/error_effects/functions/functions.rx`）**：全部调用方改为直连实际模块或 `lint/naming` 桶，调整 `dependencies.rx` 与 `functions.rx` 消除 `<Call>` 同名冲突，并更新 [todos_self_hosted.md](../../todos_self_hosted.md) `[x] EU-3`。
- **Diff**: 29 changed（1 deleted `.zig` + 4 modified `.zig` + 1 renamed `.rx` + 18 modified `.zx`/`.rx` + 2 `.py` + 本波文档），零 `--serve` 或 worktree 残留。
