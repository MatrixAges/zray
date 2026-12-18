# Plan 511: `CT-2` Compact Multi-Column Numeric Array Layout & `*.const.zx` Policy

- **Goal**: Extend `packages/lint/src/layout/` so `zxc format` and `zxc lint` format pure numeric scalar literal arrays (`>= 4` items, no comments) into compact aligned multi-column rows within 90 columns (keeping regular business arrays `>= 4` items vertical); register `.const.zx` in `lint`/`cli`/`compiler` stem resolution, exempt `*.const.zx` from the 360-line limit, forbid function implementations inside `*.const.zx` (`error[const-file]`), update `rules/代码规范.md`, reformat affected repository files, and add regression tests.
- **Baseline `stage0`**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, SHA-256 `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`).
- **Bootstrap Rule**: No `0x...` hex literals or `export const ...: T[] = [...]` inside self-hosted compiler/core/genz/lint/cli/pkgs `.zx`/`.rx` source files in this wave.

## Module Checklist

- [x] **Track 1 — Compact Multi-Column Numeric Array Layout (`packages/lint/src/layout/**`)**:
    - [x] `packages/lint/src/layout/model.zx`: add `TableInfo`, `TableLayout`, `Graph.tables`, `Break.newline`, and `Break.replace`.
    - [x] `packages/lint/src/layout/numeric_table.zx`: detect pure scalar numeric literal arrays (`>= 4` items, no comments, no trailing comma, including optional unary `-`), computing `count`, `max_width`, and `unpadded_width`.
    - [x] `packages/lint/src/layout/table_layout.zx`: choose compact single inner row when `unpadded_width <= avail` or clean aligned multi-column grid (`16`/`8`/`4`/`raw_cols`, right-aligned to `max_width`) within 90 columns.
    - [x] `packages/lint/src/layout/table_step.zx`: emit per-token gap/newline replacement breaks (`newline`, `replace`, comma tight, element right-padding).
    - [x] `packages/lint/src/layout/{scan.zx,breaks.zx,edits.zx,entry.rx}`: record `tables` on closing `]`, drive multi-column table formatting inside `breaks.zx`, support gap replacement vs idempotent comparison in `edits.zx`, and wire `line_ending` before `edits` in `entry.rx`.
- [x] **Track 2 — `*.const.zx` Policy, Length Exemption, Import Stem & Code Spec (`lint`/`cli`/`compiler`/`rules`)**:
    - [x] `packages/lint/src/policy/{filename.zx,const_file.zx,combine.zx,micro_wrapper.zx,entry.rx}`: recognize `.const.zx` suffix (`is_const`), keep `regular` checks (`zx_imports`, `zx_boundary`) active, exempt `.const.zx` from `micro_wrapper`, and report `const_function` (`kind = 12`) if `header.body`, `header.has_store`, `header.generator`, or `header.private_functions` is present.
    - [x] `packages/cli/src/cli/lint/policy/{const.zx,evaluate.zx}`: export `const_function: u8 = 12`, include `.const.zx` in `filename` diagnostic, and emit `error[const-file]` diagnostic.
    - [x] `packages/cli/src/cli/lint/source/length_diagnostic.zx`: exempt `*.const.zx` files from the 360-line limit.
    - [x] `packages/compiler/src/zx/modules/project/target/stem.zx`: strip `.const` stem before dot-extension check so `./foo.const` imports resolve cleanly to `./foo.const.zx`.
    - [x] `rules/代码规范.md`: document compact multi-column pure numeric array formatting and `.const.zx` suffix/length/no-function rules.
- [x] **Track 3 — Regression Tests (`packages/compiler/tests/**`, `scripts/test_repo_rules.py`)**:
    - [x] `packages/compiler/tests/style/format_test.zig`: verified compact numeric arrays (`16`-item single inner row, `24`-item aligned grid, `0x...` `u64` tables, signed/float tables, CRLF idempotency, commented numeric arrays staying vertical, `0..3`-item single-line, business arrays `>= 4` items staying vertical).
    - [x] `packages/compiler/tests/modules/project_test.zig`: verified `./lut.const` imports `./lut.const.zx` cleanly and `./lut.const.zx` is rejected.
    - [x] `scripts/test_repo_rules.py`: added CLI integration tests for `.const.zx` (`400`-line passes `zxc lint` + `zxc check`, bad stems rejected, default/private functions rejected with `error[const-file]`) and compact numeric array `zxc format` / `zxc lint`.
- [x] **Build, Core Reformat, Serial Verification, Stage1 Smoke & Commit**:
    - [x] Built `packages/cli` (`ReleaseSafe`, `-Dstage0=w500-stage3`).
    - [x] Ran `npm run format:zray`, confirmed clean diffs (`<= 87` cols across all 7 affected numeric-table source files; zero false positives on business arrays/comments/RX), verified `npm run format:zray:check`, and refreshed `packages/cli`.
    - [x] Ran `packages/compiler` (`zig build test -Doptimize=ReleaseSafe`, `392/392` passed), `npm run test:rules` (`55/55` passed), and `python3 scripts/check_repo_rules.py --files --check-serve` (`REPO_RULES=PASS`, `zxc lint` 0 errors / 0 warnings).
    - [x] Built `w511-stage1` (`ReleaseSmall`, `12.53 MB <= 13.00 MB`) and ran isolated `smoke_stage1.py` after 15s cooldown (`wall=11.46s <= 12.00s`, `max_rss=321MB <= 400MB`, `STAGE1_SMOKE=PASS`), then deleted temporary `w511-stage1`.
    - [x] Updated docs (`plan-511.md`, `todos_self_hosted.md`, `wave-511.md`, `HANDOFF.md`), ready for audit, commit & push.
