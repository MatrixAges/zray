# Wave 263: Ergonomics Wave A2 — E5 Flexible Formatting (`zxc fmt` / `zxc lint`)

- **Date**: 2026-12-10
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w263-stage1` (`10.83 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented E5 flexible line-wrapping rules (`docs/zx_ergonomics_and_builtin_properties_plan.md` section 6 & Wave A) across `packages/lint` and `packages/compiler/src/zx/frontend/syntax/` with **zero changes to production `.zig` files** (`PROD_ZIG +0/-0 NET=0`, `SEED_NET=0`, `0` ownership conflicts, zero bulk-formatting churn on untouched repo sources).

## 1. Key Changes

1. **RX Multiline Tag Decoupling (`packages/lint/src/rx/tag_input.zx`)**:
    - Migrated multiline XML opening tag flag from `object: scanned.force` to `multiline: scanned.force` so relaxing object wrapping does not break RX multiline tag indentation.
2. **E5 Container Classification, Spacing & Thresholds (`packages/lint/src/layout/`, `packages/compiler/src/zx/frontend/syntax/`)**:
    - Raised explicit list forcing threshold from `>= 2` to `>= 4` in `packages/lint/src/layout/projection/list.zx`, `packages/compiler/src/zx/frontend/syntax/program/order/layout_ops.zx`, and `packages/compiler/src/zx/frontend/syntax/xml/render_projection.zx`.
    - Updated `packages/lint/src/layout/gap.zx` so single-line `{}` has gap `0`, non-empty `{ a: 1, b: 2 }` keeps single interior padding spaces, and `[...]` / `(...)` omit phantom interior spaces; added `comma_byte` to `packages/lint/src/layout/const.zx` and `packages/lint/src/layout/attribute_required.zx` so 4+ argument RX calls enter layout.
    - Added `packages/lint/src/layout/forced_wrap.zx` (`forced_wraps: bool[]` in `model.zx`), updated `scan.zx` (per-container direct item count, direct comments, and internal newlines before closing token), and wired `forced_wraps` through `measure.zx`, `should_wrap.zx`, `suffixes.zx`, and `segment_width.zx` (keeping non-empty `{...}` / `[...]` as operator stop boundaries so overlong 2–3 item object/array literals wrap inside their delimiters instead of dropping after `=`), plus `!after_open` on `inline_comment` in `breaks.zx` so `{ /* keep */ }` wraps cleanly.
3. **Rule Docs & Formatting Tests**:
    - Synced `rules/代码规范.md` and `packages/skills/rx/编码约定.md` with E5 flexible wrapping rules (0/1-item single-line, single multiline arg hugging, `2..3`-item single-line when `<= 90` cols without multiline child/comment, `>= 4` items vertical, enums preserved vertical).
    - Added 4 E5 test suites + idempotency checks in `packages/compiler/tests/style/format_test.zig` covering short containers, `4+` items, overlong `2..3` items, nested multiline children, inline comments, single multiline arg hugging, enum preservation, RX attributes, and multiline XML tags.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w263-stage1`)**: `wall=10.48s, max_rss=287MB, bin=10.83MB` (`infer 4692ms, emit 3864ms, write 279ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w263-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build` + `zig build test test-stores` -> `exit 0`.
    - `packages/test`: `zig build test-rx-formatting test-ergonomics test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0` (52/52 RX formatting CLI tests + RX formatting runtime/allocation tests + all ownership/ergonomics/map/state tests passing).
    - `packages/pkgs`: `zig build` -> `exit 0`.
    - Self-check with newly built `./packages/cli/zig-out/bin/zxc`: all 15 modified `.zx` files passed `zxc lint` + `zxc fmt --check`, and untouched layout/syntax spot-check files (`edits.zx`, `projection.zx`, `entry.rx`, `rx/entry.rx`, `syntax_marks.zx`, `xml/layout.rx`) passed `zxc fmt --check` cleanly.
- **Line & Rule Audits**:
    - `总非测试 Zig 净增行数`: `+0/-0 NET=0` (`单文件最大 Zig 净增 = 0 <= 50`); `seed Zig 净变 = 0`; `unref = 0`.
    - `scripts/check_repo_rules.py` & `skills/codex-executor/scripts/audit_wave.py`: `REPO_RULES=PASS`, `AUDIT=PASS`.
