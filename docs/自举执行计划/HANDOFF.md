# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 210 = pure end-to-end `zray -> bin` `100x` perf/RSS & binary-slimming wave: `zxConvert` comptime generic struct conversion helper in `genz/analysis/growth/declarations` + `ResolveContracts`/`ResolveStoreFields` moved from `execution` to `main` `rx_analysis_facade`; full-cold `N=4` `zxc-bootstrap` improved `86.46s -> 67.86s (-18.60s / -21.5%)`, peak RSS `1,097.1 MiB -> 981.5 MiB (stage3 968.2 MiB)`, `bin` `12.63 MB -> 11.35 MB (-1.28 MB)`; 3x `smoke_stage1.py` `5.99s–6.02s / 252–253MB / 11.35MB STAGE1_SMOKE=PASS`; `calc.zx` cold `4.16s / 311.9 MiB / 167,304 B`, warm `0.00s / 12.3 MiB`; Tier 2 clean-cache `stage2 == stage3` SHA-256 `59f5bac5...` + 4/4 manifests 0 diffs; `REPO_RULES=PASS`, `AUDIT=PASS`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w210-stage2/bin/zxc-bootstrap` (`w210-stage2`, `11.35 MB`, SHA-256 `59f5bac50ca0865d67ec6076e73b3f1245c0e73d1541374fd09d21979d0978d8`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Completed Wave 209 historical test fix + `SH3-C`/`SH4-F`/`SH5-D` deletions (`cli/cache.zig`, `rx/analysis/project/contracts.zig`, `library/root.zig -192L`, `11` dead `rx_analysis_facade` ops retired).
    - Completed Wave 210 end-to-end `zray -> bin` `100x` slimming & cold speedup (`12.63 MB -> 11.35 MB`, `1.65 MB` headroom below `13.00 MB` redline, `86.46s -> 67.86s` cold `N=4`, `1,097.1 MiB -> 968.2 MiB` cold `stage3` RSS).

## 2. Wave 210 Summary & Verified Metrics

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG: +9 -10 NET=-1`, `MAX_SINGLE=+1`, `SEED_NET=+0`, `EFF_RX_ZX=+825`, `unref=0`, `micro_wrap=0`, zero violations, zero serve/zig leftovers).
- `check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- Full-cold `N=4` `zxc-bootstrap` (`zray -> bin`, empty `--cache-dir`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`):
    - `w210-stage2`: **`67.86s real` (`201.26s user / 12.93s sys`), `1,029,193,728 B` (`981.5 MiB` max RSS), `11,896,848 B` (`11.35 MB`) bin** (vs `fdaee99c9`: `86.46s / 1,097.1 MiB / 12.63 MB`).
    - `w210-stage3`: **`69.35s real` (`208.48s user / 13.19s sys`), `1,015,185,408 B` (`968.2 MiB` max RSS), `11,896,848 B` (`11.35 MB`) bin**.
    - Bitwise fixpoint: `sha256(w210-stage2) == sha256(w210-stage3) == 59f5bac50ca0865d67ec6076e73b3f1245c0e73d1541374fd09d21979d0978d8` + 4/4 manifests (`main`, `execution`, `io`, `host`) 0 diffs.
- 3x `smoke_stage1.py --bin .zig-cache/verification-tmp/w210-stage2/bin/zxc-bootstrap`: `5.99s / 252MB`, `6.02s / 253MB`, `5.99s / 252MB`, `bin=11.35MB` (`STAGE1_SMOKE=PASS`).
- `calc.zx` (`packages/cli/zig-out/bin/zxc` ~`16 MB`): cold `4.16s / 311.9 MiB / 167,304 B`, cache populate `0.72s / 168.5 MiB`, warm `0.00s / 12.3 MiB`.
- `packages/compiler test`, `packages/pkgs build`, `packages/cli build + test`, `verify_tier1` (`test-arena`, `test-verification`), 16 `packages/test` suites (`test-expression-bindings`, `test-tagged-union`, `test-cache-codec`, `test-semantic-cache`, `test-persistent-cache`, `test-rx-runtime`, `test-library-link`, `test-reduce-floating` 362 cases, `test-filter-traces`, `test-map-traces`, `test-toolchain` 8/8, `test-backend-publish`, `test-scanner-metadata`, `test-expression-preparation`, `test-template-preparation`, `test-type-parser`) + `store_paths_test.ts` (16/16) + `watch_test.ts` (1/1): ALL PASS. (Pre-existing `test-rx-task-output` and `test-object-reduce` confirmed identical on `w204-stage2`, 0 regressions.)

## 3. Next Wave Priority

1. **Resume `docs/todos_self_hosted.md` self-hosting deletions (`--wave-gate`)** now that `bin` sits at `11.35 MB` (`1.65 MB` headroom below `13.00 MB`) and end-to-end cold perf/RSS are back below Wave 192 levels (`67.86s`):
    - High-leverage self-contained candidates meeting `PROD_ZIG_NET <= -1,000` & `DEL_FILES >= 2`:
        - `cli/compilation/{state,emit}.zig` + `cli/rx/preparation/` or `cli/library/` (`SH5-2`/`SH5-3`), OR
        - `compiler/rx/{modules,root,schema}.zig` (`SH4-1`), OR `compiler/verification` (`verification/`), keeping `packages/core/` untouched and passing `audit_wave.py --wave-gate --check-serve`.
2. **Optional future `100x` follow-ups** (can be tackled alongside or after self-hosting):
    - `execution_genz_facade`'s `LowerEntryDeclarations` (`json_decode` duplicate `__text > 200 KB` across `main` and `execution`) and eliminating the remaining `102`/`138` dual `call`+`callValue` modules.
