# Plan 512: `CT-3` `std:float/codec` Table Consolidation & First-Principles `genz` BCE

- **Goal**: Extend `packages/genz/src/analysis/bounds/` from first principles so `staticUpperBound` consumes `FactKind.LessConst` bounds on `PathKey` and supports monotonic constant `Multiply`/`Add` (with overflow guards); consolidate `packages/std/src/float/` lookup tables into a single compact hex `tables.const.zx` (reusing `power_of_five_128` for both `fast_float` and `Dragonbox64`, deleting `dbox64_words_0..4.zx`, `dbox64_cache.zx`, `power_words_0..4.zx`, `power_of_five.zx`, and `dbox32_cache.zx`); add positive + negative BCE regression tests; verify full Dragonbox/fast_float/std:json Oracles and isolated float benchmark parity (`>= 94%` vs `zsimd`).
- **Baseline `stage0`**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, SHA-256 `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`).
- **Bootstrap Rule**: No `0x...` hex literals, top-level `export const ...: T[]`, or `*.const.zx` inside self-hosted `packages/genz/` (`packages/std/src/float/` is NOT compiled by `stage0`).

## Module Checklist

- [x] **Track 1 (`packages/genz/src/analysis/bounds/{fact_upper.zx,replay_bound.zx,check.zx,upper_bound.zx}`) — First-Principles `genz` BCE**:
    - [x] `packages/genz/src/analysis/bounds/fact_upper.zx` (`45` lines): extract tightest `FactKind.LessConst` (`fact.len - 1`) bound for a `PathKey`.
    - [x] `packages/genz/src/analysis/bounds/replay_bound.zx` (`64` lines): replay bound transformations with overflow-guarded `Multiply` and `Add` alongside `ShiftLeft`/`ShiftRight`/`Divide`.
    - [x] `packages/genz/src/analysis/bounds/check.zx` (`358` lines): pass `facts` to `staticUpperBound` (`<= 360` lines).
    - [x] `packages/genz/src/analysis/bounds/upper_bound.zx` (`349` lines): consume `facts` / `factUpper`, stop at `known` bound on composite variables, support commutative `Multiply`/`Add`, use `replayBound`.
    - [x] Verified `zxc format` and `zxc lint --no-comments` pass with `0` errors and `0` warnings.
- [x] **Track 2 (`packages/std/src/float/**`) — Unified Compact Hex Lookup Table**:
    - [x] Generated `packages/std/src/float/tables.const.zx` (`366` lines, `max_col=83`), cross-checked bit-for-bit against upstream `fast_float` `fast_table.h`, upstream `dragonbox.h`, and existing `dbox64_words_0..4` / `dbox32_cache`: exports `power_of_five_128` (`1,338` `u64` hex words), `dbox32_cache` (`78` `u64` hex words), and `decimal_powers` (`23` `f64` values).
    - [x] Updated `eisel_lemire.zx`, `eisel_lemire_slow.zx`, `dragonbox64_core.zx`, `dragonbox32_core.zx`, `decimal_power.zx`, and `index.zx` to use `./tables.const` and BCE-provable guards (`OOB=0`, zero `IndexOutOfBounds` in emitted Zig).
    - [x] Deleted all `13` obsolete table/dispatch files (`dbox64_words_0..4.zx`, `dbox64_cache.zx`, `power_words_0..4.zx`, `power_of_five.zx`, `dbox32_cache.zx`).
    - [x] Verified `zxc format` and `zxc lint --no-comments` exit `0` on `packages/std/src/float/`.
- [x] **Track 3 (`packages/test/tests/language/literals_patterns_test.zig`) — BCE Soundness Regression Tests**:
    - [x] Added positive + negative soundness test for `LessConst` + scaled/offset indices (`q * 2`, `idx + 1`, `2 * q`, `1 + idx`) on `export const` `.const.zx` table, verifying `IndexOutOfBounds == null` when guarded (`q < 4`) and preserved safety check (`IndexOutOfBounds != null`) when guard is too loose (`q < 5`).
- [x] **Serial Verification, Isolated Benchmark, Stage1 Smoke & Push**:
    - [x] Rebuilt `packages/cli` (`ReleaseSafe`, `-Dstage0=w500-stage3`).
    - [x] Passed `test-literals-patterns` (`ReleaseSafe`), `test-standard-float` (`6,213` Dragonbox Oracle + `5,033` `fast_float` Oracle + zero-alloc + E2E), `test-standard-json` (`448` conformance Oracle + extended + E2E), `packages/compiler` unit tests, `npm run format:zray:check`, `npm run test:rules` (`55/55`), and `check_repo_rules.py` (`REPO_RULES=PASS`).
    - [x] Built `zray_bench` (`--mode app --optimize fast --no-cache`) and verified isolated float benchmarks after 15s cooldown: `parse_canada_floats` `2.508 GB/s` vs `zsimd` `2.225 GB/s` (`112.71%` PASS), `format_canada_floats` `2.252 GB/s` vs `zsimd` `2.141 GB/s` (`105.18%` PASS).
    - [x] Built `w512-stage1` (`ReleaseSmall`, `12.51 MB <= 13.00 MB`) and passed isolated `smoke_stage1.py` (`wall=11.47s <= 12.00s`, `max_rss=322MB <= 400MB`, `STAGE1_SMOKE=PASS`), then deleted temporary `w512-stage1`.
    - [x] Updated `plan-512.md`, `todos_self_hosted.md`, `wave-512.md`, and `HANDOFF.md`; ready for audit, commit & push.
