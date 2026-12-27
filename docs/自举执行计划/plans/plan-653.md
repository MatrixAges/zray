# Plan 653: `DX-78` General `genz/bounds` Proof Upgrades + `std:compress` Cleanup + `[x] BT-23` / `[x] DX-68(1)` Closeout

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, 3 strictly disjoint tracks), `AR-31` strict separation (ZERO edits under `skills/blood-as-teacher/`).
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w652-stage3/bin/zxc-bootstrap` (`14,917,392 B` / `14.23 MiB`, `SHA-256 9345cbb4d3aac57cf43ba6f090ee39973757ce0b14811b3c87991366195d2158`)

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`genz-bounds-dx78`)

**`--owns`**: `packages/genz/src/analysis/bounds/`, `packages/genz/src/analysis/functions/body/execute/lower_with_plan.rx`, `packages/genz/src/analysis/functions/errors/query.zx`, `packages/genz/src/analysis/facts/sources/collect.zx`

- [x] Wire optional `types?: Types` (`core/type_table/model.Table`) into `bounds/prove` + callers and support compile-time `FixedArray<T, N>` static length in `static_length.zx` / `access_info.zx`.
- [x] Extend `invariant.zx` (with `invariant_preserves.zx`, gated strictly on `length_only == true`) to preserve `NonEmpty` / `SameLength` through `Conditional` branches, `Field(Scope/Conditional/Iteration, fld)` projections, and bounded nested length-invariant `Iteration`s.
- [x] Add `FrameKind.RecordAccessFact` + `mutation_epoch` reuse for sequential/RMW same-index `Index` & `ListUpdate` accesses (failing closed across `InvalidateSym` and checkpoints, never leaking `previous` `i - 1`).
- [x] Add boolean `CondAssumptions`, `LessVar` resolution with `Subtract` margin, and `Field(Conditional, field)` projection in `upper_bound` / `upper_step` / `witness_upper` / `witness_step` for coupled conditional bounds.
- [x] Make `loop_leaves.zx` & `loop_scalar_bound.zx` branch-sensitive (`Leaf { id, aliases }`, budget `<= 32` leaves / `<= 1024` steps, per-branch `Scope`/`Conditional` field update collection) for multi-branch loop state bitmask upper-bound closure (`fused_fill.zx`, `block_fast_fused.zx`).

### Track 2 (`std-compress-dx78-cleanup`)

**`--owns`**: `packages/std/src/compress/`

- [x] Clean up redundant `& 15` / `& 1023` / `& 4095` masks and bounds checks in `inflate/fused_fill.zx`, `inflate/block_fast_fused.zx`, and `inflate/fused_table.zx`, relying on `DX-78` bounds proofs (`bits <= 15`, `f.i < size`, `s.end - 1`).
- [x] Audit `deflate/emit_block.zx` (`<= 355` lines) for any duplicated length guards while preserving the cross-module entry guard and zero per-iteration `IndexOutOfBounds`.

### Track 3 (`bounds-tests-dx78`)

**`--owns`**: `packages/test/tests/bounds/`

- [x] Add 5 positive tests to `bounds_elimination_test.zig` covering `FixedArray<T, N>`, element-only `if/else` & nested loop `NonEmpty` preservation, same-index dynamic RMW reuse, coupled boolean conditions, and multi-branch loop bitmask state + `Field(Conditional)` reads.
- [x] Add 5 negative soundness tests (emitted `IndexOutOfBounds != null` + runtime `zig test` `error.IndexOutOfBounds`) to `bounds_soundness_test.zig` covering uncoupled conditions, inverted polarity, unmasked loop branch, `push` in one arm, and `mut` resize invalidating same-index reuse.

### Continuation Fix Tracks (Post `packages/test` Audit)

- [x] **Track A (`packages/genz/src/analysis/bounds/simple_expr.zx`, `step_expr.zx`, `step_block.zx`, `invariant.zx`)**: Fix `RecordAccessFact` self-proof via `Object` double-visit (`evaluation` + `values`), isolate `Match` / `UnionMatch` / `Transform` / `BinaryOperator.Coalesce` / empty-body `Switch` case expressions with checkpoints, fix postcondition `Iteration` body-before-condition order, and merge `invariant_check.zx` directly into `invariant.zx` to eliminate `micro-wrapper`.
- [x] **Track B (`packages/genz/src/analysis/expressions/read/vector.zx`)**: Emit `@as([N]Elem, target)[@intCast(value)]` for `source.proven == true` runtime vector indexing using `emitMaterialize` + `fixedArray` before `initialize(emitOrigin(...))`.
- [x] **Track C (`packages/test/tests/bounds/`)**: Add 4 negative soundness tests (`Object`, `Match`, `Transform`, `Coalesce`) and 1 positive runtime `Vec<u8, 16>` repeated-index elimination test.
- [x] **Build Strip Alignment**: Align `.strip = if (optimize == .safe or optimize == .fast) true else null` in `packages/cli/build.zig` and `packages/compiler/build.zig` (`+0` net lines) to fix Zig 0.17.1 LLVM `-Ofast` `SIGSEGV`.

## Orchestrator Serial Verification & Closeout Checklist

- [x] Verify `zxc lint` (0 errors), `zxc format --check` (`0`), `git diff --check`, `<= 360L`, ZERO `skills/blood-as-teacher/` edits
- [x] Monolithic ReleaseSmall 3-stage `w653-stage1..3` (`-Dgenerated-partitions=0`, `--timeout 600 --max-rss-mb 12288`, `stage2 == stage3` = `14,950,224 B`, `SHA-256 26e29add...`)
- [x] Rebuild `./zig-out/bin/zxc` (`29,393,248 B`) with `$S3` and inspect `tmp/blood-as-teacher-lab/inspect/gzip_bench.zig` (`emitBlock` frequency loop L13–125, `fillFused`, `inflateBlockFastFused` free of body `IndexOutOfBounds`)
- [x] Full serial verification matrix with final `$S3` (`packages/{compiler,pkgs,cli}`, all 13 `packages/test` steps)
- [x] 3x idle `smoke_stage1.py --bin "$S3"` (`10.11s/252MB`, `10.06s/254MB`, `10.18s/252MB`)
- [x] Idle `compress_gzip` check on final `./zig-out/bin/zxc` (`gzip_enc_text` `3.092ms/0.55x`, `gzip_enc_bin` `3.644ms/0.72x`, `gzip_dec_text` `0.875ms/4.97x`, `gzip_dec_bin` `1.835ms/2.54x`, `match=True` 4/4)
- [x] Health check date (`2026-12-27 11:03`), `audit_wave.py --wave-gate --check-serve --unreferenced-bin "$S3"` (`AUDIT=PASS`, `DIFF=63`, `EFF_RX_ZX=+1400`, `unref=0`), `check_repo_rules.py`, `test_repo_rules.py` (`29/29`), pin `w653-stage3`, clean temp stages/caches, update docs, commit (`feat(genz,std): ...`) & push
