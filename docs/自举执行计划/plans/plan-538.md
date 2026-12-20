# Plan 538: Bootstrap Binary Size & Emit Performance Headroom Recovery (`--diagnosis-gate`)

> Status: Completed
> Base `stage0`: `.zig-cache/verification-tmp/w537-stage3/bin/zxc-bootstrap` (`12.80 MB`, `13,422,032 B`, `11.38–11.74s`, `420 MB` RSS)

## A/B Decision

- **KEEP** Track 1 (`packages/genz/` hot-path optimizations):
    - `has_atomic.zx` O(1)+SIMD, `eligible_non_atomic.zx` dedup, zero-alloc `qualify.zx` cut steady-state `emit` by `~260ms` and `wall` by `~0.27s` (`11.38–11.44s` -> `11.12–11.17s`).
- **REVERT** unused `std:cli` drop (`packages/compiler/build/standard.zig`):
    - `zxc-bootstrap` compiles `packages/cli`, which imports `std:cli` (`arguments/spec/check_commands.zx:1`); removing it from `bootstrap_modules` caused `InvalidParserSource` in `cli`.
- **REVERT** 1024B cross-partition leaf-copy cap (`7` files under `packages/compiler/src/backends/zig/`):
    - `w538-stage3` (with 1024B cap active, bit-exact `stage2 == stage3`): **`12.96 MB` (`13,588,064 B`, `+182.5 KB` worse vs `stage1`), `__TEXT.__text +167.9 KB`, `emit 7209–7258ms` (`+200ms` worse vs `stage1`), Run 1 `12.68s` FAIL** — `zxc_bridge` ABI wrapper overhead outweighed cross-partition deduplication.

## Kept Changes

- [x] `packages/genz/src/analysis/types/has_atomic.zx`: O(1) root kind fast-path + 16B SIMD `bytes.indexOfScalar(types.kinds, 0, kind_atomic)`.
- [x] `packages/genz/src/analysis/state/borrowing/{eligible_non_atomic.zx,eligible_input.zx}` + `packages/genz/src/analysis/invocation/execution/policy.zx`: eliminate duplicate `hasAtomic` scan per call expression.
- [x] `packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx`: zero-allocation fast path using scalar current item + lazy empty overflow arrays (preserving exact LIFO DFS order).
- [x] Restored `packages/compiler/build/standard.zig` (`std:cli` required by `zxc-bootstrap` when building `packages/cli`).
- [x] Reverted the 7 1024B-cap files under `packages/compiler/src/backends/zig/`.

## Serial Integration & Verification (Main Executor)

- [x] Clean build `w538-stage1` (from `w537-stage3`) -> `w538-stage2` -> `w538-stage3`, confirm bit-exact `stage1 == stage2 == stage3` and size `<= 12.79 MB` (`13,422,016 B` / `12.80 MB`, `-16 B` vs `w537-stage3`).
- [x] 4 isolated `smoke_stage1.py` runs on `w538-stage3` (`<= 1200 MB`, `<= 12.0s`, `<= 13.00 MB`).
- [x] Full regressions (`compiler ReleaseSmall`, `pkgs ReleaseSmall`, `cli install test -j2 ReleaseSafe`, `test-fs2b/fs2c/fs2d/ownership-contracts`, `test-ergonomics/toolchain/standard-cli`, `test-standard-resources -j1 ReleaseSmall`).
- [x] Isolated cold `zray -> bin` probe (`copy_bytes.rx --no-cache`) under `/usr/bin/time -l`.
- [x] Read-only `-Dgenerated-partitions=2` size & 2-run smoke probe (temporary prefix deleted immediately after measuring).
- [x] `unref == 0`, `format.mjs --check`, `REPO_RULES=PASS`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve`.
- [x] Promote `w538-stage3`, remove `w538-stage{1,2}` and `w537-stage3`, write `wave-538.md` & `HANDOFF.md`, commit `feat(...)` & push.
