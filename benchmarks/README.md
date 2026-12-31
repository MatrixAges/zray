# Benchmark receipts

Edit the JSON files in [receipts](receipts/). Each schema v1 receipt identifies a suite by slug, commit and UTC timestamp,
records a sanitized machine profile and toolchain versions, and lists watched paths, results and measurement caveats.
Each result has a name, metric, numeric value and unit. Optional fields include baseline, ratio, RSS in MiB, checksum
(as text) and notes.

Run from the repository root. The first command refreshes the tables. The second checks the receipts and detects edits
inside generated sections.

```sh
python3 scripts/bench_receipts.py --render
python3 scripts/bench_receipts.py --validate --privacy-check --check
```

Use `--check-stale` to compare watched paths against HEAD. Unknown commits produce a warning and are skipped.
Use `--mark-stale --render` to archive outdated results and refresh the status labels.

## Compiler bootstrap

<!-- bench:begin bootstrap_stage1 -->

**Suite** stage1-bootstrap-smoke · **Commit** `22242fe7f` `current` · **Date UTC** 2026-12-23T09:58:55Z · **Machine** macOS arm64, Apple Silicon (arm64), 12 cores, 24 GB · **Toolchains** zig 0.17.1, zxc w579-stage3 (ReleaseSmall)

| Name                | Metric              | Value | Unit      |
| ------------------- | ------------------- | ----: | --------- |
| wall_median_s       | Median wall time    | 11.37 | s         |
| wall_mean_s         | Mean wall time      | 11.38 | s         |
| max_rss_mb          | Peak RSS            |   427 | MB        |
| binary_size_mb      | Binary size         | 14.28 | MiB       |
| modules_analyzed    | Modules analyzed    | 11240 | modules   |
| functions_generated | Functions generated |  5849 | functions |

**Caveats**

- Measured sequentially on an idle macOS arm64 host with 3 isolated runs using smoke_stage1.py default ceilings (12.0s / 1200MB).
- ReleaseSmall 4-partition cold bootstrap binary (14,978,352 bytes).

<!-- bench:end -->

## Blood and zray fast

[Original measurements, section 5.1](../docs/blood_as_teacher.md)

<!-- bench:begin blood_bvr_baseline -->

**Suite** blood-as-teacher-bvr-core-27 · **Commit** `7af639629` `historical` · **Date UTC** 2026-12-23T04:32:40Z · **Machine** macOS arm64, Apple Silicon (arm64), 12 cores, 24 GB · **Toolchains** blood 0.0.19, zxc fast (version unrecorded)

| Name               | Metric |    Value | Unit | Baseline |  Ratio | RSS (MiB) |             Checksum |
| ------------------ | ------ | -------: | ---- | -------: | -----: | --------: | -------------------: |
| vec_sum_i64        | Median |    0.897 | ms   |    0.327 |   2.74 |     32.45 |  4345562413545316847 |
| vec_index_write    | Median |    0.882 | ms   |    0.883 |    1.0 |      2.03 |                  585 |
| vec_push_pop       | Median |   19.518 | ms   |    1.961 |   9.95 |    117.59 |        7999998000000 |
| vec_push           | Median |   17.624 | ms   |    1.921 |   9.17 |    117.61 |                  511 |
| bytes_push         | Median |   17.965 | ms   |     0.91 |  19.75 |     21.34 |              4000128 |
| str_push           | Median |    5.207 | ms   |     0.45 |  11.57 |     42.61 |               203624 |
| u64_to_str         | Median |   58.377 | ms   |   17.172 |    3.4 |      32.5 |  8048202122250759841 |
| vec_sort_u64       | Median |    4.989 | ms   |    0.606 |   8.24 |     12.73 | 16704508262310475366 |
| vec_sort_str       | Median |    0.998 | ms   |    1.298 |   0.77 |      6.23 |  7950942634379697200 |
| heapsort           | Median |   46.968 | ms   |   48.318 |   0.97 |     25.97 | 12501212581290341983 |
| particles          | Median |   59.671 | ms   |   85.357 |    0.7 |      2.34 |  3184925146738312960 |
| nbody              | Median |    68.69 | ms   |   54.881 |   1.25 |      1.97 |  7590811516298630182 |
| hashmap            | Median |     2.96 | ms   |     2.51 |   1.18 |     86.02 | 14051425449198887717 |
| map_u64_lookup     | Median |    1.787 | ms   |    0.309 |   5.79 |     16.14 | 13369913820321557215 |
| map_insert_u64     | Median |  116.639 | ms   |   12.448 |   9.37 |   1318.27 |              4199424 |
| map_str_insert     | Median |    5.535 | ms   |    0.902 |   6.14 |     58.95 |  6898234883196532076 |
| map_count_words    | Median |   54.026 | ms   |    5.578 |   9.68 |      2.05 |                 8069 |
| nested_map_vec_mut | Median |   20.555 | ms   |     3.56 |   5.77 |    597.59 | 11007074721065753643 |
| ast_enum_fold      | Median |    3.266 | ms   |    2.535 |   1.29 |      5.56 |  8146892985291328775 |
| closure_hof_chain  | Median |    3.777 | ms   |    0.663 |    5.7 |     33.17 |   512388086628231246 |
| fails_propagate    | Median |    5.557 | ms   |    1.685 |    3.3 |      1.97 |  6118373315698586992 |
| diff_10k           | Median |    2.562 | ms   |    1.935 |   1.32 |     32.28 |  8842405553188482456 |
| bitset_and         | Median |    0.084 | ms   |    0.048 |   1.76 |      7.94 |              2502005 |
| arena_alloc_20k    | Median |    0.313 | ms   |    0.295 |   1.06 |      3.81 |  4157623800711223101 |
| str_join           | Median |   11.314 | ms   |   11.087 |   1.02 |     65.58 |  1578049624353074157 |
| alloc_churn_mixed  | Median |   12.954 | ms   |   15.181 |   0.85 |    709.95 |  9191024116632253036 |
| forest_lru_64x64   | Median | 3101.604 | ms   |   12.876 | 240.88 |     87.39 | 12251306639844429737 |

**Caveats**

- Value and RSS refer to zray fast. Baseline is Blood. Ratio is fast / Blood as published in §5.1.
- All 27 scalar workloads ran sequentially in isolation. Blood, fast and safe returned identical u64 checksums.
- Date and commit identify the first published table. Core count and memory use the current host profile.
- Pre-BT-12..25 baseline snapshot before Blood-inspired optimization waves.

<!-- bench:end -->

## Kit 4-way data structures

[Design and 37-structure matrix](../docs/zx_kit_data_structures_plan.md)

<!-- bench:begin kit_4way_baseline -->

**Suite** kit-4way-data-structures-37 · **Commit** `a4bdf2486` `current` · **Date UTC** 2026-12-31T12:05:00Z · **Machine** macOS arm64, Apple Silicon (arm64), 12 cores, 24 GB · **Toolchains** blood 0.0.19 (#54f5e63e), zig 0.17.1, zxc ReleaseFast (zxc.zig.input.v139)

| Name                   | Metric |  Value | Unit | Baseline | Ratio | RSS (MiB) |             Checksum | Notes                                           |
| ---------------------- | ------ | -----: | ---- | -------: | ----: | --------: | -------------------: | ----------------------------------------------- |
| linked_list_churn      | Median |  1.712 | ms   |     1.56 |   1.1 |      2.14 | 10319248054213488941 | zig 1.028ms (1.67x); blood_rss 2.16MiB (0.99x)  |
| deque_window           | Median |  1.564 | ms   |    1.281 |  1.22 |      2.02 |  4915100406024150180 | zig 1.223ms (1.28x); blood_rss 1.98MiB (1.02x)  |
| lru_dual_bound         | Median |  2.027 | ms   |    2.176 |  0.93 |      2.25 | 16518707699090536795 | zig 2.561ms (0.79x); blood_rss 2.31MiB (0.97x)  |
| heap_d4_update         | Median |  1.397 | ms   |    2.036 |  0.69 |      2.45 | 17511718569863828474 | zig 1.751ms (0.80x); blood_rss 2.44MiB (1.01x)  |
| circular_buffer_ring   | Median |  0.299 | ms   |    0.191 |  1.57 |      1.97 |   221895056107433579 | zig 0.290ms (1.03x); blood_rss 2.00MiB (0.98x)  |
| linked_hash_map_order  | Median |  1.305 | ms   |    1.232 |  1.06 |      2.28 |  5410347083973329750 | zig 1.947ms (0.67x); blood_rss 2.27MiB (1.01x)  |
| top_k_stream           | Median |  0.186 | ms   |    0.272 |  0.68 |      2.03 | 14530063484249903764 | zig 0.150ms (1.24x); blood_rss 1.95MiB (1.04x)  |
| multi_map_chains       | Median |  1.224 | ms   |    1.224 |   1.0 |      2.34 | 12425746518049324274 | zig 1.516ms (0.81x); blood_rss 2.47MiB (0.95x)  |
| multi_set_ops          | Median |  1.056 | ms   |    1.342 |  0.79 |      2.41 |  3735402249923477220 | zig 1.759ms (0.60x); blood_rss 2.83MiB (0.85x)  |
| bi_map_churn           | Median |  1.583 | ms   |    1.807 |  0.88 |      2.23 | 11965297243672276357 | zig 3.285ms (0.48x); blood_rss 2.27MiB (0.99x)  |
| disjoint_set_uf        | Median |  1.234 | ms   |    1.262 |  0.98 |      2.12 | 18065337187441808185 | zig 1.183ms (1.04x); blood_rss 2.16MiB (0.99x)  |
| sparse_set_ops         | Median |  1.493 | ms   |    1.369 |  1.09 |      2.06 | 11325432215556067869 | zig 1.338ms (1.12x); blood_rss 2.08MiB (0.99x)  |
| sparse_map_ops         | Median |  1.435 | ms   |    1.299 |   1.1 |       2.2 |  1721827527691011960 | zig 1.241ms (1.16x); blood_rss 2.11MiB (1.04x)  |
| bit_vector_rank_select | Median |  3.691 | ms   |    3.604 |  1.02 |       2.0 |  2313198110212772810 | zig 3.550ms (1.04x); blood_rss 1.97MiB (1.02x)  |
| bloom_filter_blocked   | Median |  0.695 | ms   |    0.726 |  0.96 |      2.11 |  7506073561769711701 | zig 0.694ms (1.00x); blood_rss 2.12MiB (0.99x)  |
| ordered_map_btree      | Median |   2.38 | ms   |    2.191 |  1.09 |      3.91 | 12816476374666383730 | zig 2.057ms (1.16x); blood_rss 3.14MiB (1.24x)  |
| ordered_set_rank       | Median |  3.598 | ms   |    2.961 |  1.22 |      4.61 |  7652587744747706505 | zig 2.753ms (1.31x); blood_rss 3.62MiB (1.27x)  |
| skip_list_ordered      | Median |  2.869 | ms   |     2.99 |  0.96 |      3.88 | 14148899633065427407 | zig 2.723ms (1.05x); blood_rss 4.02MiB (0.96x)  |
| fenwick_prefix         | Median |  2.524 | ms   |    3.786 |  0.67 |       3.0 | 16614889988266865522 | zig 2.350ms (1.07x); blood_rss 2.52MiB (1.19x)  |
| segment_tree_lazy      | Median | 13.963 | ms   |   16.655 |  0.84 |      5.16 |  8530306974700153108 | zig 12.652ms (1.10x); blood_rss 4.84MiB (1.06x) |
| matrix_ikj_mul         | Median |   0.94 | ms   |    0.467 |  2.01 |      3.61 |  7054240009702168260 | zig 0.940ms (1.00x); blood_rss 3.02MiB (1.20x)  |
| trie_radix_prefix      | Median |  0.887 | ms   |    0.683 |   1.3 |      2.45 | 14248175493989051538 | zig 0.801ms (1.11x); blood_rss 2.52MiB (0.98x)  |
| trie_map_lookup        | Median |  0.864 | ms   |    0.845 |  1.02 |      2.56 |    80655473145896455 | zig 0.776ms (1.11x); blood_rss 2.52MiB (1.02x)  |
| suffix_array_lcp       | Median |  0.081 | ms   |    0.063 |  1.29 |      2.28 |  5607992631430554469 | zig 0.057ms (1.44x); blood_rss 2.11MiB (1.08x)  |
| inverted_index_gallop  | Median |  2.387 | ms   |    1.726 |  1.38 |      2.88 | 11718037715620168151 | zig 1.795ms (1.33x); blood_rss 2.33MiB (1.23x)  |
| symspell_lookup        | Median |  0.857 | ms   |    0.854 |   1.0 |      5.44 | 10140544416937036443 | zig 1.672ms (0.51x); blood_rss 3.92MiB (1.39x)  |
| fuzzy_map_myers        | Median |  4.234 | ms   |    3.762 |  1.13 |       2.7 | 13457322999262291791 | zig 3.622ms (1.17x); blood_rss 2.42MiB (1.12x)  |
| interval_tree_stab     | Median |  2.866 | ms   |    1.869 |  1.53 |      2.41 |  6052774692212427496 | zig 1.744ms (1.64x); blood_rss 2.50MiB (0.96x)  |
| kd_tree_knn            | Median |  0.816 | ms   |    0.859 |  0.95 |      2.39 | 12721427397376544164 | zig 0.793ms (1.03x); blood_rss 2.30MiB (1.04x)  |
| bk_tree_hamming        | Median |  1.622 | ms   |    1.265 |  1.28 |      2.22 |  4366739317033891572 | zig 1.316ms (1.23x); blood_rss 2.08MiB (1.07x)  |
| vp_tree_metric         | Median |  2.035 | ms   |     1.92 |  1.06 |      2.33 | 10731527952782641447 | zig 1.881ms (1.08x); blood_rss 2.22MiB (1.05x)  |
| graph_csr_algos        | Median |  0.189 | ms   |    0.137 |  1.38 |      2.48 |  7678955701807758284 | zig 0.118ms (1.60x); blood_rss 2.45MiB (1.01x)  |
| persistent_map_hamt    | Median |  1.006 | ms   |    1.267 |  0.79 |      4.89 |  5764574552088740473 | zig 1.259ms (0.80x); blood_rss 5.02MiB (0.98x)  |
| persistent_set_hamt    | Median |  0.971 | ms   |     1.24 |  0.78 |      4.19 | 16754554668600103059 | zig 1.194ms (0.81x); blood_rss 4.38MiB (0.96x)  |
| persistent_vec_trie    | Median |  0.443 | ms   |    0.389 |  1.14 |      5.69 |  6716047742083684033 | zig 0.316ms (1.40x); blood_rss 3.88MiB (1.47x)  |
| persistent_stack_share | Median |  0.138 | ms   |    0.096 |  1.44 |      2.34 |  2762119338032094927 | zig 0.080ms (1.73x); blood_rss 2.42MiB (0.97x)  |
| history_time_travel    | Median |  0.401 | ms   |    0.335 |   1.2 |      3.17 |  6197692269317008400 | zig 0.222ms (1.80x); blood_rss 2.34MiB (1.35x)  |

**Caveats**

- Value and RSS refer to zray fast. Baseline is Blood 0.019; Notes also record pure Zig 0.17.1 ReleaseFast latency and Blood RSS ratios.
- All 37 workloads ran sequentially in isolation on an idle macOS arm64 host; zray fast, zray safe, Blood, and Zig produced identical u64 checksums across all 37 rows, with 0/37 RSS outliers above 1.50x Blood.
- Rust source parity is maintained in benchmarks/kit_4way/rust/main.rs (rustc toolchain not installed on this host).
- Remaining cross-module small-handle register ABI and dead Allocator parameter pruning are tracked under BT-15 and BT-26.

<!-- bench:end -->
