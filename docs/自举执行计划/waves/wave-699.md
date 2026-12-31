# Wave 699 — `KIT-4`（域 IV 文本/检索 6 类与域 V 空间/度量树 4 类）

结论：完成 `KIT-4`（`packages/kit` 新增 **94** 个纯 `.zx` 文件，累计 **31 类 / 357 `.zx`**，零 `.zig`/`.d.zx`/`zig:*`/`memory.*`/注释），全部 **5/5** 单测套件（10/10 测试）全绿（32s），**31/31** 项四方基准 `0` 校验和偏差，10 个新行 `--emit-zig` 全量产出。

- **Tests**: `test-kit-pilot` (4.95s)、`test-kit-containers` (6.40s)、`test-kit-ordered` (6.24s)、`test-kit-text` (7.25s)、`test-kit-spatial` (6.39s, 全暴力差分 `0` 偏差) 全部 2/2 PASS；`format:zray:check` 与 `zxc lint --no-comments` PASS。
- **Benchmarks (`zray_fast` vs `Blood` / `Zig`, `Rust` skipped)**: `symspell_lookup` `0.873ms` (`1.03x`/`0.56x`, RSS `6.25MiB`), `trie_radix_prefix` `0.897ms` (`1.18x`/`1.33x`, RSS `2.42MiB`), `trie_map_lookup` `0.975ms` (`1.22x`/`1.30x`, RSS `2.47MiB`), `kd_tree_knn` `0.873ms` (`1.25x`/`1.10x`, RSS `3.28MiB`), `fuzzy_map_myers` `5.082ms` (`1.38x`/`1.40x`, RSS `2.64MiB`), `bk_tree_hamming` `1.774ms` (`1.42x`/`1.34x`, RSS `4.36MiB`), `inverted_index_gallop` `2.666ms` (`1.56x`/`1.53x`, RSS `7.06MiB`), `vp_tree_metric` `3.513ms` (`1.97x`/`2.01x`, RSS `3.55MiB`), `interval_tree_stab` `3.593ms` (`2.11x`/`2.24x`, RSS `11.09MiB`), `suffix_array_lcp` `0.150ms` (`2.44x`/`2.82x`, RSS `2.39MiB`) — `failures=0 checksum_mismatches=0`.
- **Gate**: `PROD_ZIG=+0`、`SEED_NET=+0`、`packages/website/` 与 `packages/compiler`/`packages/genz` 零改动、零 `.blood/` 残留。

- 域 IV 文本与检索（46f）：压缩 Radix `trie`（10f）、`trie_map`（12f，改用公开 `encoding.decodeUtf8(copy(...))`）、倍增基数桶排 + Kasai LCP `suffix_array`（12f，多文档 `doc_id == none_doc` 隔离）、扁平双遍有序 `inverted_index`（12f，稀有词优先跳跃求交）。
- 域 IV/V 模糊与空间/度量树（48f）：`symspell`（7f，OSA 滚动行）、`fuzzy_map`（9f，3-gram + Myers 64 位并行）、`interval_tree`（7f，零递归平衡树）、`kd_tree`（11f，迭代 Quickselect 2D/ND）、`bk_tree`（8f，复用 `fuzzy_map.myersDistance` + 单指令汉明）、`vp_tree`（6f，L1/L2/Cosine）。
- 关键修复：`vp_tree/metric_dist.zx` 的 `Metric.Cosine` 改为满足三角不等式的弦距 `sqrt(2*(1-cos))`（修正 `1-cos` 违反三角不等式导致的漏剪枝）；`interval_tree_stab.zx` 改用 `stab`/`overlap` 对齐四方 `orig` 值校验；另登记 `DX-109`。
- 四方基准探针（留待 `KIT-6`）：`interval_tree_stab`（RSS `11.09` vs `2.50MiB`）、`inverted_index_gallop`（`7.06` vs `2.30MiB`）、`bk_tree_hamming`（`4.36` vs `2.06MiB`）暴露热循环临时栈/结果切片 Arena 留存；`vp_tree_metric` 与 `suffix_array_lcp` 需核查内联/边界证明。
