# Wave 740 Plan — Close `DX-149` (`unsigned_narrow` capture peeling + `masked-try-unsigned-or-zero` lint + `.try_u*.or_zero` cleanup)

## Preconditions

- Pinned `stage0`: `.zig-cache/verification-tmp/w736-stage3/bin/zxc-bootstrap` (`17,051,648 B`, SHA-256 `130fd2aed6dc52bd58ba396b58347aeeaecb04f189bb1ce102a462d7c67d21c8`).
- Clean worktree on `master`; 0 worktrees; strictly `Workspace="inherit"`, `Model="Gemini Hydrogen (High)"`.
- Zero production `.zig` changes (`PROD_ZIG = +0/-0`); never touch `packages/website/`; subagents must NOT run `zig build`, `zxc build`, `zxc-bootstrap`, or global `zxc format --write`.

## Concurrent Implementation Tracks (Disjoint `--owns`)

### Track A — `unsigned_narrow` capture peeling + `masked-try-unsigned-or-zero` semantic lint + tests

- `--owns`: `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_{bound_ref,scalar,upper_bound}.zx`, `packages/lint/src/semantic/pitfalls/semantic/`, `packages/test/tests/semantic_lint/pitfalls_test.ts`, `packages/test/tests/ergonomics/integer_widening_test.zig`
- [x] Update `findRefinementBound` / `sameBoundPath` in `unsigned_narrow_bound_ref.zx` to use `peelCapture(local, sym)` so outer guard bounds propagate into `loop`/callback captures, and update callers in `unsigned_narrow_scalar.zx` & `unsigned_narrow_upper_bound.zx`.
- [x] Implement `masked_try_unsigned_or_zero.zx` in `packages/lint/src/semantic/pitfalls/semantic/`, wire into `collect.zx`, and add positive/negative tests in `pitfalls_test.ts` + outer-guard `loop` capture & aligned optional comparison tests in `integer_widening_test.zig`.

### Track B — Clean up `.try_u*.or_zero` in `packages/std/src/{rand,crypto,regex,math}`

- `--owns`: `packages/std/src/rand/`, `packages/std/src/crypto/`, `packages/std/src/regex/`, `packages/std/src/math/`
- [x] Replace masked `.try_u8.or_zero` with `.trunc_u8` in `std/rand/le/{append_u64,append_u64_tail}.zx` and `std/crypto/kdf/pbkdf2_{256,512}.zx`.
- [x] Eliminate all 7 `.try_u8.or_zero` in `std/regex/dfa/equiv_classes.zx` and audit/clean provable `.try_u*.or_zero` across `std/regex/` (`29 -> 13`) and `std/math/` (`9 -> 1`) while keeping unprovable paths fail-closed.

### Track C — Clean up `.try_u*.or_zero` in `packages/std/src/{zlib,compress,float_std,float}`

- `--owns`: `packages/std/src/zlib/`, `packages/std/src/compress/`, `packages/std/src/float_std/`, `packages/std/src/float/`
- [x] Clean provable masked & bounded `.try_u*.or_zero` in `std/compress/` (`17 -> 7`) and `std/zlib/` (`26 -> 7`, including `fse_build.zx`, `huffman_decode.zx`, `huffman_fill.zx`, `gunzip.zx`, `dynamic_header.zx`, `inflate_block.zx`, `zstd/decompress.zx`).
- [x] Clean provable bounded/masked `.try_u*.or_zero` in `std/float_std/` (`34 -> 26`: `decimal.zx`, `eisel_lemire.zx`, `parse32.zx`) and `stage0`-compatible `std/float/` (`16 -> 8`: `dragonbox32_core.zx`, `append_exponent.zx`), preserving unprovable signed conversions fail-closed.

## Serial Verification & Closure (Main Agent Only)

- [x] Kill all subagents (`kill_all`), check `.try_u*.or_zero` count dropped sharply (`159 -> 70`) and masked full-width hits `== 0`.
- [x] Run Batch 1 (`packages/compiler` test + root `zig build` + `packages/cli` test) and Batch 2 (`test-integer-widening`, `test-semantic-lint`, `test-standard-rand`, `test-standard-regex`, `test-standard-compress`, `test-standard-float`, `test-standard-core-resources`, `test-standard-bt8-security`).
- [x] Rebuild monolithic `stage1` (`ReleaseSmall -Dgenerated-partitions=0 -Dstage0=.../w736-stage3/bin/zxc-bootstrap`), run idle `smoke_stage1.py --profile release-small-mono` and `--report-unreferenced --workspace`.
- [x] Check off `[x] DX-149` in `docs/todos_self_hosted.md`, update `plan-740.md`, write `wave-740.md`, update `HANDOFF.md`, pass `check_repo_rules.py` & `audit_wave.py --wave-gate`, commit (`feat(compiler): ...`), and push `origin/master`.
