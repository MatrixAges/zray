# Wave 588: 完成 `BT-9` 5 级测试纯度自动分级、裁决缓存与 1-Hop 增量路由

**结论**：完成 `BT-9`（`--wave-gate`，零新语言语法、免重编 `stage0`）：实现编译器 5 级 `TestTier` 自动纯度分级（`Pure`/`TargetPure`/`Sandboxed`/`HostEffectful`/`Uncacheable`）、基于无 Span 规范 IR + `<Provider>` 绑定的 BLAKE3 裁决缓存，以及 `zxc test` 全套纯 ZX/RX 执行引擎与 1-Hop / `--all-reaching` 增量选测路由。

- **指标**：`PROD_ZIG=+177/-2`（`NET=+175`，单文件最大 `+46`，`CAP<=50`）、`SEED_NET=+0`、`EFF_RX_ZX=+1643`（`prod_add=+2553`，`new_files=29`）、`smoke_stage1.py` `wall=11.63s max_rss=424MB bin=14.60MB STAGE1_SMOKE=PASS`、`AUDIT=PASS PLAN=OK GATE=wave`、`REPO_RULES=PASS`。
- **编译器 `TestTier` 分级与绑定摘要**：在 `packages/compiler/src/rx/analysis/context/test_tier/` 以纯 ZX 实现传递依赖分析、5 级纯度判别、`std:os` 与 `<Provider>` 替换检测及省略 Span 位置信息的规范 `transitive_ir_digest` / `provider_bindings_digest`（`test_tier.zig` 仅 36 行薄胶水）。
- **CLI `zxc test` 引擎与裁决缓存**：新增 `arguments/entry/test.zx`、`cli/compilation/cache/test_verdict/`（纯 ZX JSON 编解码与按键规则分桶）及 `cli/test_runner/`（`discover`/`build_graph`/`route`/`run_binary`/`render` 与 RX 三阶段编排），并在 `cli/build/standard.zig` 补齐 `std:sys/process` 跨边界 `columns.view` 适配。
- **验证与门禁全绿**：`packages/compiler` (`zig build test` + `bootstrap-stage`)、`smoke_stage1.py`、`packages/cli` (`build` + `test`)、`test-standard-bt9-test-tier` (3/3)、`test-standard-bt8-security` (4/4)、`test-standard-test-doubles` (9/9)、`format:check`、`test:rules` (53/53) 全过；计划见 [plan-588.md](../plans/plan-588.md)，pinned `stage0` 见 [HANDOFF.md](../HANDOFF.md)。
