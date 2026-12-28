# Plan 672: Close `[x] DX-88`, `[x] BT-22`, and `[x] BT-12`

## Track A: `[ ] DX-88` Test Cache & OOM Fix (`--owns packages/cli/build.zig, packages/test/build.zig, build.zig, scripts/verify_tier1.py, scripts/test_verify_scripts.py`)

- [x] Add `-Dzxc=<path>` prebuilt executable reuse option to `packages/cli/build.zig`, `packages/test/build.zig`, and root `build.zig` (`conformance`).
- [x] Default `packages/test/build.zig` `optimize` to `.safe` (aligning with root `build.zig` so Debug 64-partition `593MB libzxc_host.a` / `__eh_frame` bloat does not trigger on default runs while explicit `-Doptimize=Debug` remains intact).
- [x] Forward `--zxc` / freshly built `packages/cli/zig-out/bin/zxc` into `packages/test` steps in `scripts/verify_tier1.py` and add unit test coverage in `scripts/test_verify_scripts.py`.

## Track B: `[x] BT-22` + `[x] BT-12` Deflate Chain Matcher (`--owns packages/std/src/compress/deflate/level_two_table_wide.zx`)

- [x] Replace 256 KB 2+4-way slab + lazy lookahead (`350L`) in `packages/std/src/compress/deflate/level_two_table_wide.zx` with a 192 KB 1-way 4B short + 8B 1-way head + `u16` prev-delta chain (`walkLong`, max 20 steps, early stop >= 64).
- [x] Upgrade `heads` in `level_two_table_wide.zx` from untagged `pos1` to 31-bit hash tags (`nl = ((hl >> 16) +% at).trunc_u32` / `ns = ((hs >> 16) +% at).trunc_u32`) and guard `s.cur + s.best.len < n` in `walkLong` (cutting `binary_mix` false `u64` misses from `499,759 -> 2` and eliminating `IndexOutOfBounds`).
- [x] Pass `zxc format --write` and `zxc lint --no-comments` cleanly (`268L`).

## Verification & Closeout

- [x] Rebuild root `ReleaseFast` `./zig-out/bin/zxc` (`31,337,472 B`) with `-Dstage0=.zig-cache/verification-tmp/w671-stage3/bin/zxc-bootstrap`.
- [x] Run `test_verify_scripts.py` (`10/10`), `packages/cli` tests with `-Dzxc`, and 5 consecutive `packages/test` suites (`test-standard-compress` 155.95s / 1.26GiB then 35.70s / 849MiB incremental, `test-bounds-proof` 29.61s / 695MiB, `test-mut` 41.44s / 772MiB, `test-bt17` 33.54s / 656MiB, `test-ownership-contracts` 153.62s / 995MiB) with `-Dzxc` under `--max-rss-mb 4096` (`packages/test/.zig-cache = 1.9G` vs `47G`).
- [x] Run all 4 isolated `--assert-target` gates (`BT-22` BVR `3/3`, `BT-22` sub `PASS`, `BT-12` BVR `9/9`, `BT-12` sub `PASS`) plus full 4-row `compress_gzip` (`gzip_enc_text 0.77x`, `gzip_dec_text 0.92x`, `gzip_enc_bin 0.79x`, `gzip_dec_bin 0.71x`).
- [x] Update `docs/todos_self_hosted.md`, `plan-672.md`, `wave-672.md`, and `HANDOFF.md`, verify `AUDIT=PASS` & `REPO_RULES=PASS`, commit and push.
