# Wave 631 Summary (`MVS-6b` Benchmark `mut` Migration & Isolated Perf Verification)

**Result**: Migrated core Blood-parity benchmarks (`skills/blood-as-teacher/zray_bench/rows/`) to idiomatic `mut` projections, `mut m.get(k) ?? default` slot mutation, `copy(in.backing.slice(...))`, and recursive `mut` `buildAstNode` (`AR-31` pure benchmark commit, `PROD_ZIG: +0 -0`), achieving major speedups and RSS drops with 0 checksum/golden mismatches.

- **Metrics (Isolated `run_bench.py` vs Blood / Pre-migration `w629` Baseline)**:
    - `nested_map_vec_mut`: `2.260ms / 10.44 MiB` (`0.45x` Blood `4.991ms` / `1.40x` Blood `7.47 MiB`; was `10.108ms / 18.89 MiB`, **4.5x faster, -45% RSS**).
    - `forest_lru_64x64`: `8.141ms / 23.34 MiB` (`0.67x` Blood `12.077ms` / `1.32x` Blood `17.72 MiB`; was `18.323ms / 23.34 MiB`, **2.25x faster** with `zx.drop` preserved).
    - `alloc_churn_mixed`: `10.106ms / 2.92 MiB` (`0.73x` Blood `13.799ms` / `1.12x` Blood `2.61 MiB`).
    - `map_count_words`: `4.454ms / 2.09 MiB` (`0.83x` Blood `5.365ms` / `0.96x` Blood `2.17 MiB`; was `8.346ms`).
    - `str_push`: `0.425ms / 2.06 MiB` (`1.00x` Blood `0.425ms` / `1.02x` Blood `2.02 MiB`).
    - `ast_enum_fold`: `3.109ms / 4.36 MiB` (`1.25x` Blood `2.480ms` / `1.01x` Blood `4.33 MiB`; RSS down from `7.50 MiB`).
    - `map_insert_u64`: `14.114ms / 2.19 MiB` (`1.21x` Blood `11.701ms` / `0.91x` Blood `2.41 MiB`).
    - `interner_100k`: `0.857ms / 34.03 MiB` (`2.10x` Blood `0.408ms` / `4.02x` Blood `8.47 MiB`).
    - Binary & checks: `zray_fast` `713,512 B` / `1,088` syms (`nm -gU`: `3`) vs `blood_bench_bin` `565,948 B` / `47` syms (`nm -gU`: `2`); `failures=0`, `checksum_mismatches=0`, `golden_mismatches=0`.
- **Benchmark Migrations**: Switched `nested_map_vec_mut.zx`, `map_count_words.zx`, and `interner_100k.zx` to `mut ... = m.get(k) ?? ...` (emitting `getOrPutDefaultPtr`/`getOrPutDefaultEntry`), `forest_lru.zx` to `mut` node projections + `copy(in.backing.slice(...))` (verified `zx_abi.zx.drop` in emitted Zig), and `build_ast.zx` + new `build_ast_node.zx` to `mut` recursive tree construction (`+81/-356` net lines across modified files + 135L `build_ast_node.zx`).
- **Verification**: `zxc format --check`, `zxc lint` (0 errors across all 6 files), `test_repo_rules.py` (`23/23`), `check_repo_rules.py` (`REPO_RULES=PASS`), and `git diff --check` all passed.
