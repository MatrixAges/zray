# Wave 381: 去双遍所有权审计与非自举网关拆离（W376/W378/W380 收口）

**结论**：消除 `shared_generation.zig` 重复 `auditOwnership` 并将 5 个非自举网关/求解器/硬件 traits 路由移至 `execution_compiler_facade`，恢复冷启动并修复遍历所有权。

- **Smoke**: `bin=12.74 MB`, `wall=8.54s`（Tier 1 复测 `8.14s`）, `max_rss=276MB` (`gateway_strings=0`)
- **Calc**: `calc_bin=167,224 B`, `cold=1.35s / 309.7 MiB`, `warm=0.63s / 167.4 MiB`, `hot=0.02s / 12.2 MiB` (`stdout=42`)
- **Verify**: `Tier 1 PASS`（12/12, `363.1s`）, `ZXC_CHECK_OWNERSHIP=1` `main`/`execution`/`io`/`host` 全 `total=0`

## 核心改动

- **消除双遍所有权审计与修复 `slot_every`**：移除 `shared_generation.zig` 冗余 `auditOwnership` 并补齐 `library.zig`/`uniqueness` 单遍审计及 `slot_every.zx` 全量可达传播（`smoke` 由 `11.07s` 降至 `8.14–8.54s`）。
- **非自举操作拆离至 `execution_compiler_facade`**：迁移 `HardwareBinaryTraits`、`SolverSessionPrepare`、`SolverSessionFormat`、`GatewayRoutePublish`、`RxGatewayRoutes`，`zxc-bootstrap` `gateway_strings=0`。
- **修复遍历所有权与浅拷贝**：新增 `execute/clone_state.zx`（保留 `BorrowingText` 持久切片外层浅拷贝），在 `resume_walk.zx` 与 `unwrap_walk.zx` 独立克隆 `State`，解决 `batch_test` `ReleaseSmall` 段错误。
- **波次文档与指标解析精简化**：冻结 `perf_rss_100x_diagnosis.md` 止于 Wave 380，确立单波 `wave-NNN.md`（~12–20 行）规范、`HANDOFF.md` 限 `<= 35` 行指针，并更新 `parse_docs.ts` 直读 `waves/wave-381+.md`。
- **Diff**：`packages/` 涉及 35 个文件（`git diff --shortstat -- packages/`: `33 files changed, 374 insertions(+), 306 deletions(-)` + 新增 `clone_state.zx`、`slot_every.zx`）。
