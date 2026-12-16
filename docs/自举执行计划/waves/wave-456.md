# Wave 456: CB-2a 新建 `packages/simd/` 向量化数据结构包与微基准

**结论**：完成 `[x] CB-2a`：搭建内部基础包 `packages/simd` 与 4 大核心向量化原语（`SimdMap`、`SimdScanner`、`SimdBitSet`/`DenseBitSet`、`SimdBlake3`，均自带 `comptime` 标量回退以兼容 `-fno-llvm`），零污染用户态 `packages/std`；全量 `Debug` 与 `ReleaseSafe` 单元测试零泄漏通过，完成 `ReleaseFast` 基准实测并入库。

- **Bench**: `SimdScanner` `indexOfScalar=76.00 GB/s`, `isAsciiOnly=37.58 GB/s`, `skipWhitespace=22.87 GB/s`, `findXmlDelimiter=7.16 GB/s`（全超 `>= 2 GB/s` 目标）；`SimdMap`（交错 `Entry` + ARM64 NEON `shrn` 4-bit 掩码 + 三角探测）`14.45–14.68 ns/op`（较线性探测 `2.07x` u64 82% / `2.52x` bytes 80% / `2.38x` bytes 85%，受 M 系列 L2 延迟下限约束）；`DenseBitSet` `55.1M ops/s`（`1.88x–1.98x`），`Roaring` `0.99x–1.07x`；`SimdBlake3` `2.27 GB/s`（`0.94x` vs Zig 标准库内部 SIMD，逐字节等价）
- **Verify**: `packages/simd` `zig build test -Doptimize=Debug`、`ReleaseSafe` 零内存泄漏全过；`ReleaseFast` 微基准全通；`pnpm run test:rules 49/49`、`REPO_RULES=PASS`、`AUDIT=PASS`（沿用固定基线 `w454-stage3`，未改 `compiler`/`std`）

## 核心改动

- **包骨架与 `SimdMap` / `SimdScanner`（`packages/simd/{build.zig,build.zig.zon,README.md,src/{root,config,hash_map,scanner}.zig}`）**：通过 `has_working_vector_reduce` 守卫兼容非 LLVM 后端；`SimdMap` 采用 16B 控制字组、交错 `Entry` 布局与 ARM64 NEON 4-bit 半字节掩码及三角步长探测；`SimdScanner` 覆盖标量/多分隔符/空白/标识符/行尾/XML 字符与 ASCII 判定。
- **`SimdBitSet`、`SimdBlake3` 与全套测试/基准（`packages/simd/src/{bitset,blake3}.zig`, `packages/simd/tests/*`）**：`SimdBitSet` 实现 `4096` 稀疏/稠密自动升降级与向量化 `DenseBitSet`；`SimdBlake3` 实现 4/8 路并行块压缩与流式状态机并对齐 `std.crypto.hash.Blake3`；`bench.zig` 独立测量 4 类原语真实吞吐与加速比。
- **Diff**: 新增 `packages/simd/` 14 个受控文件，零 `@ptrCast`、零源码内联 `test`、零 `--serve` 或 worktree 残留。
