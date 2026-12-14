# Wave 386: 全冷三阶段固定点晋升（w386-stage3）与 S2 第二波-b 收口

**结论**：以 Wave 385 源码执行全冷三阶段位一致固定点自编译（`w386-stage1 == w386-stage2 == w386-stage3`，`ce0e2b50...`），将移除 45 项裸有副作用 `std:*` 导出正式固化入新固定 `stage0`；修复随新 `stage0` 暴露的 `cli/build/standard.zig` 能力 ABI 类型名、`std/src/zlib/root.zig` 遗留 `&.{...}` 值传递及 `test-build-modes` 未透传 `-Dstage0` 问题，通过全量 Tier 1 + Tier 2 矩阵回归后勾选 `[x] S2 收口`。

- **Smoke**: `bin=12.72 MB`, `wall=8.16s`（3 轮 `8.16–8.18s`，Tier 1 复测 `8.50s`）, `max_rss=275MB`（`275–276MB`）
- **Boot**: `boot_cold=110.57s / 1095.5 MiB`（`w386-stage3`, `13,341,360 B`, SHA-256 `ce0e2b50417a1b702185c4f23e299cd6fa16b94959966c2ce23da5b90db455fc`, 热重编 `0.41s / 45.7 MiB`）
- **Calc**: `cold=4.04s / 310.0 MiB`, `b1=3.39s / 237.1 MiB`（首跑 `4.05s`）, `hot=0.63s / 238.2 MiB`（热编; 全命中 `0.00s`）, `calc_bin=166,296 B`（stdout `42`）
- **Verify**: `Tier 2 PASS`（`STAGE1==STAGE2==STAGE3`, 6 清单 `main/execution/io/host/cli/pkgs` `4,778/4,230/271/291/1,956/234` `.zig` 零差异, `Tier 1 12/12 473.9s`, Batch 1 `14/14` + `test-build-modes` + Batch 2 `12/12`, 四包 `ownership total=0`, `unref 0f/0e` `12,417/12,472`, 8 包 `src lint` 0 错）

## 核心改动

- **`cli/build/standard.zig` 对齐 `Fs` 能力 ABI 类型**：将 `packages/cli/build/standard.zig` 中 7 处已移除裸 `FileSystem.<fn>` 类型引用更新为 `FileSystem.__zx_cap_Fs__<fn>`（`chmod`/`readdirMetadata`/`readFilePrefix`/`mkdir`/`statBytes`/`lstat`/`stat`），使 `packages/cli` 适配新 `w386-stage3` 引导器。
- **修复 `test-build-modes` 遗留问题**：在 `packages/test/build.zig` 与 `build_test.ts` 中透传 `ZXC_BUILD_MODES_STAGE0` / `ZXC_BUILD_MODES_PARTITIONS`，并修复 `packages/std/src/zlib/root.zig` 3 处遗留 `&.{ .data = input, .level = -1 }` 指针字面量为值传递 `.{ ... }`，使 `test-build-modes` 全套 264 项 zlib + 72 项声明 + 25 项调用全过（且核实 `compiler` 二进制 SHA-256 仍与 `w386-stage3` 一致）。
- **固定 `w386-stage3` 与清理旧缓存**：三阶段 `w386-stage1`（`108.53s / 1091.0 MiB`）→ `w386-stage2`（`108.04s / 1095.0 MiB`）→ `w386-stage3`（`110.57s / 1095.5 MiB`）三位同值；更新 `.cleanup-keep` 与 [HANDOFF.md](../HANDOFF.md)，删除 `w384-stage3` 及中间目录并执行 `clean_build_artifacts.py --apply` 释放 `3.73 GiB`，勾选 `[x] S2 收口`。
- **Diff**：生产 `.zig` 共 `+14/-14 NET=0L`（`cli/build/standard.zig +11/-11`, `std/src/zlib/root.zig +3/-3`）；测试构建 `test/build.zig +2/-0` 与 `build_test.ts +4/-0`；其余为 `.cleanup-keep` 与本波规划/台账文档。
