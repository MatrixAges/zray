# Wave 407 (`H-barrel-opt`)

**结论**：修复 `type_shards` 扫描整包回退与死类型裁剪、`uniqueness` 入口不可达函数裁剪并裁除 `execution_facade` 中零调用的 `TypeShardsBatch`/`TypeShardsFinish` 死分支，使 `main` 分区产物恢复 65 shard 隔离、`types.zig` 从 `1.85 MB` 降至 `93.7 KB`（`-95.0%`）、真实 ABI 声明从 `37,828` 降至 `14,376`（`-62.0%`），Tier 2 三阶段自编译以 `-Dgenerated-partitions=4` 逐字节收敛并晋升新 `stage0`（`w407-stage3`，`Segment __TEXT=13,398,459 B`，较基线降 `18,820 B`）。

- **Smoke & Tier 2**：`w407-stage3` `BIN_BYTES=13,604,016 B`（`12.97 MB`，`Segment __TEXT=13,398,459 B < 13,418,496 B`）、Stage2 == Stage3 `SHA-256=bd12ee512fe0ae37032168a64076d8442cb55e3c8749cf02b979cdf247df933b`；`smoke_stage1.py` 实测 `wall=8.86s, max_rss=277MB, bin=12.97MB`（`STAGE1_SMOKE=PASS`）。
- **Verify**：`TIER1_VERIFY=PASS (12/12, 211.4s)`、`test-types-sharding` + `test-ownership-contracts`（148/148）+ `test-shortcut-lint` + `test-semantic-lint` 全绿、4-manifest `--partitions 4` `ZXC_CHECK_OWNERSHIP=1 total=0`、7 包 `zxc lint` 退出 0、`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, unref_repo=0f/0e, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **修复 `type_shards` 整包回退并按全分区扫描裁剪死 ABI 类型**：`scope/scan.zx` 跳过 `const <alias> = @import(...)` 声明位，阻止 `signatures.zig` 重扫误设 `abi_whole=true`；`root_files.zx` 与 `root_scope.zx` 在隔离模式（`root.zig` 且 `partitions>0`）下分扫 `root_files` 与 `part_files`，经 `buckets.zx`/`facade_aliases.zx`/`bucket_paths.zx` 丢弃不可达死声明，`types.zig` 降至 `93,683 B`、死 ABI 声明减 `62.0%`。
2. **修复 `uniqueness` 不可达函数隔离与审计对齐**：`library.zig`、`uniqueness/{summaries.zig,program/driver.zig}` 与 `topology/{model.zx,collect.rx,reachable.zx}` 仅保留从 `roots` 与非 `type_only` 入口可达的局部函数；`loop_copy/analyze.zx` 同步按 `plan.flags.isNotEmpty` 跳过已内联/不可达体，防止未调用 barrel 导出污染共享 helper 唯一性或触发假冲突。
3. **裁除 `execution_facade` 零调用操作与补齐回归测试**：移除 `execution_facade` 中外部零引用的 `TypeShardsBatch` 与 `TypeShardsFinish` 分支释放代码体积，并在 `types_sharding/fixture.zig`（`compareIsolated`）与 `ownership/returns_test.zig` 新增双向回归测试。

- **Diff**：`PROD_ZIG +21 -2 (net +19, max_single=+12 library.zig)`，`EFF_RX_ZX +123 (raw +316/-144, net +172, new_files=1, SEED_NET=0)`。
