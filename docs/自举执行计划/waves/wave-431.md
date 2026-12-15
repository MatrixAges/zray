# Wave 431 (`S6b`: 迁移 `packages/test` 14 个运行期 `.store.rx` 夹具至 `.state.zx`)

**结论**：完成 `S6b`——将 `packages/test` 全部 `14` 个运行期/集成测试 `.store.rx` 夹具及关联 `.rx`/`.zx`/`.zig`/`.ts` 调用方迁移为 `.state.zx`（`createState`）、`<State>` 与 `useState`（保留兼容固定 `stage0` 的双语法窗口，仅剩 `3` 个纯旧语法编译检查夹具延后至 `S6c` 一并拆除），并修复 `state_hooks` 直接提交、`genz` 并发回收集合回收与约束图同步跨度 `3` 项底层问题。

- **Stage1 & Verify**：`w431-stage1`（`-Doptimize=ReleaseSmall`）`bin=12.80 MB` (`13,423,424 B <= 13,631,488 B`)，`Segment __TEXT=13,214,455 B < 13,418,496 B`；空闲 `smoke_stage1.py` `wall=9.78s max_rss=335MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；`test-state` `119/119`、`test-state-runtime` `33/33`、`test-rx-store-loop`（`request_test` `7/7`、`sparse_request_test` `1/1`、`batch_test` `5/5`、`run_test.ts` `1/1`）、`test-store-reclamation`（`23/23`）、`test-gateway` `90/90`、`test-wasm-protocol` / `test-napi-*` / `test-process-entry` / `test-library-*` / `test-rx-*` / `test-stores` 全通、`verify_tier1.py` `12/12 PASS`（`283.6s`）、`format:check` `exit=0`、`test:rules` `44/44`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## 核心改动

1. **运行期状态夹具全迁移（`packages/test/tests/`：`14` 个 `.store.rx` 删除）**：迁移 `targets/{wasm,napi}`、`runtime/{process_entry,gateway}`、`library/runtime/store`、`library_publish/fixtures/store`、`rx/runtime/store{,/io,/dual}` 与 `stores/loop` 全部 `.store.rx`、`$store`、`setter` 与只读观察入口至 `.state.zx` / `<State>` / `useState`，将 `borrowed_tail.zx` 切为非变异 zero-copy `in.slice(1, in.length)`；仓内仅余 `rx/{attributes/runtime,inference/store,inference/parallel}` 3 个旧语法夹具留待 `S6c`。
2. **只写状态直提零拷贝（`packages/compiler/src/rx/analysis/state_hooks/ast_lower/`）**：新增 `can_direct_commit.zx` 与 `direct_commit` 标记，在不读值且非分支间写入时直接生成 `$__state_u = rhs` 跳过 `copy(__cur_N)`，并隔离 `w.is_dispatch` 空钩子索引与 `resolve_graph_reject.zx` `syncSpans` 填充。
3. **存储代数自动退避与可失败回收（`packages/genz/src/analysis/store/{epoch,regions}/`、`reclamation/*.zig`）**：对齐多根自动回收阈值（`dead > 2*live && dead >= 16384`）并暴露可失败 `tryReleaseRetired`（由 `releaseRetired` 包装），配合 `reclamation` 宿主调用链通过全部内存回归。

- **Diff**：`PROD_ZIG +0 -0 NET=+0 (SEED_NET=+0)`，`EFF_RX_ZX +234 (eff +278/-44, raw +1152/-486 net +666, new_files=20, deleted_rx=14)`。
