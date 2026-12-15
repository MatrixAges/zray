# Wave 419 (`S4a`: Per-Slice Independent Three-Epoch Accounting & Evacuation)

**结论**：完成单根与多根 State 的 per-slice 独立三纪元内存域（`SliceArena`）记账与按切片疏散，彻底消除单热点切片更新触发同根冷切片冗余搬迁的问题；Zig 原生百万次更新存活堆稳定在 `164,920 B`、RSS 零漂移（`2,801,664 B`），Node E2E 百万次更新 RSS 平台波动仅 ~64 KB。

- **Stage1 & Verify**：`w419-stage1`（`-Doptimize=ReleaseSmall`）`BIN=12,914,512 B`（`12.32 MB` <= `13,631,488 B`），`Segment __TEXT=12,701,449 B < 13,418,496 B`；`smoke_stage1.py` `wall=10.25s max_rss=281MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；7 核心包 `zxc lint --no-comments` 全 `exit=0`；`TIER1_VERIFY=PASS (12/12, 641.8s)`；`test-state` 94/94 零泄漏（Zig 10⁶ 基准：`live_100k=500k=1m=164,920 B`，`rss_100k=500k=1m=2,801,664 B`，`hot_evac=5,347`，`cold_evac=0`）、`test-state-runtime` 24/24（Node 10⁶ E2E：`rss_100k=100,352,000 B -> 500k=100,401,152 B -> 1m=100,417,536 B`）、`test-rx-state-app` 8/8；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, micro_wrap=0, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **单根 per-slice `SliceArena` 与首写 `elseBranch` 记账（`genz/analysis/store/`）**：拆分独立 `slice_arenas[i]`、按切片 `evacuateSlice` / `tryEvacuateSlice` / `promoteDirtySlices` 与跨切片安全引用源构造 `buildSliceSrc`，root 头部 `evacuate` 仅复制指针元数据，冷切片首写保持 `dead_bytes=0` 避免 `releaseRetired()` 误触发疏散。
2. **多根（`root_count > 1`）完全同步 per-slice 隔离与提交路径**：新增无数据竞争的 `buildSliceSrcMulti`（按 `SLOT_ROOTS` 与 `touched` 锁所有权校验）、`evacuateSliceRoot` / `tryEvacuateSliceRoot` / `promoteDirtySlicesMulti`、`accountSliceDeadBytes` / `rollbackSliceCountings` 与 per-root `drainPendingRoot` / `releaseRetired` / `deinit`，清理废弃 `multi_evacuate_{promote,setup,ids,types}.zx`。
3. **测试与压测全覆盖（`packages/test/tests/state/`）**：新增 `slice_reclamation_test.zig`（单/多根结构断言、冷 64KB+热 2000 次隔离、5000 次跨切片借用、多根跨根事务与 `-OReleaseFast` 10⁶ 更新 RSS 平台基准）并注册至 `root.zig`，并在 `runtime_e2e_test.ts` 追加单根 10⁶ E2E 与多根隔离 E2E 测试。

- **Diff**：`PROD_ZIG +0 -0 (SEED_NET=0)`，`EFF_RX_ZX +5081 (eff +6168/-1087, raw +8715/-2113, new_files=27, del=4, unref=0)`。
