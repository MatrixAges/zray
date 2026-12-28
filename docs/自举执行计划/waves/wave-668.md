# Wave 668 — `[x] PW-3` Three-Stage Bit-Exact Self-Bootstrap Fixed Point & `stage0` Promotion

- **Conclusion**: 完成 `[x] PW-3`，在干净缓存下执行单分区 `ReleaseSmall` 三阶段自编译 `w665-stage3 -> w668-stage1 -> w668-stage2 -> w668-stage3`，`stage1 == stage2 == stage3` 逐字节完全一致（`FIXED_POINT=EXACT`），并通过 3 次空闲隔离冒烟、新版 `ReleaseFast` 主程序重编及全套 `compiler`/`pkgs`/`cli`/`packages/test` 回归；正式晋升 `w668-stage3` 为新 `stage0`，解锁后续 `PW-4` 与自举源码使用容器式 `<Provider>` 及 ZX `Context` 参数。
- **Metrics**: `stage1==stage2==stage3=14.49 MiB (15,196,560 B, -Doptimize=ReleaseSmall -Dgenerated-partitions=0, SHA-256 4e6a36a5abdb53f43a3d4b858dfee0db31d8350b82ae5943bf3d86075ff5cd9f)` | `zxc_fast=31,272,432 B` | `smoke_stage1(3x, ReleaseSmall)=10.91s/256MB, 10.58s/256MB, 10.69s/256MB (vs same-tier w665-stage3 10.24-10.30s/254-255MB/14.41 MiB: +0.34~+0.61s, +1~2MB, +82KB/+0.54%, 11819 modules, 6614 fn, ast_check=PASS, STAGE1_SMOKE=PASS)` | `packages/{compiler,pkgs,cli}=PASS` | `test-{state,rx-formatting(74/74),zx-import-order,standard-bt9-test-tier(4/4),module-generation,bounds-proof,ownership-contracts,bt17,mut}=PASS` | `REPO_RULES=PASS (32/32 OK)` | `unref=0` | `AUDIT=PASS`
- **Changes**:
    - **三阶段自编译与不动点**：以 `w665-stage3` 起跑，三阶段均实现逐字节零差异（`15,196,560 B` / `14.49 MiB`，较 `w665-stage3` 仅 `+82 KB`）。
    - **`stage0` 晋升与基线验证**：更新 `.cleanup-keep` 与 `HANDOFF.md` 锁定 `w668-stage3`；用新 `stage0` 重建 `ReleaseFast` `./zig-out/bin/zxc` 并通过全仓编译器、包管理、CLI 与 9 项核心测试套件。
    - **缓存与临时阶段清理**：确认 `--report-unreferenced` 零未引用发现后，回收 `w668-stage1`/`w668-stage2` 及旧版 `w665-stage3`。
- **Diff**: docs & bootstrap pointer sync only (`PROD_ZIG +0/-0`, `EFF_RX_ZX +0`, `SEED_NET=+0`, `GOV=0`)
