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
