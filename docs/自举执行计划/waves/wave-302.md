# Wave 302: `hints/binary.zx` Captured-Left Widening Fix & Full `packages/genz/src` Redundant-Widen Zeroing

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **Wave Type**: Analyzer binary-hint bugfix + self-hosted integer-widening cleanup Part 2 (`packages/genz/src`; `PROD_ZIG +0/-0 NET=0`, `SEED_NET=+0`, `unref=0`, `unref_repo=0f/0e`)

## 1. Analyzer Fix (`hints/binary.zx`) & Regression Tests

1. **Root Cause Found via `genz` Cleanup**:
    - In [packages/compiler/src/zx/analysis/analyzer/expressions/hints/binary.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/hints/binary.zx), line 58 (`if (right != null) return right`) unconditionally pushed a `u32` RHS hint onto `node.first` even when `node.first` was a non-literal captured `u64` binding or loop field (e.g., `names + (id - source.publication_base)` or `outer_scope.symbols + argument`), causing spurious `u64 cannot be implicitly narrowed to u32` diagnostics.
    - Fixed by guarding integer `right` hints with `!untypedNumber({ tree, node: node.first })` (mirroring line 48's existing guard for `left`).
2. **Added 2 Regression Tests**:
    - Added 2 tests in [packages/test/tests/ergonomics/integer_widening_test.zig](../../../packages/test/tests/ergonomics/integer_widening_test.zig) covering captured `u64` locals inside `loop(...)` added to parenthesized `u32` arithmetic, comparisons against `u32` locals (`==`, `>`), and untyped integer literal left operands (`1 + in.base` remaining `u32`).

## 2. `packages/genz/src` Pilot, Full Unwrap & 6-Package Census

1. **`genz/ast` Pilot (`w302-pilot`)**:
    - Structurally unwrapped `18` redundant `integers.widen*` spans across `12` files under `packages/genz/src/ast/` (`2` unused `std:integer` imports pruned), formatted cleanly, and passed `smoke_stage1.py` (`10.57s / 253MB / 11.31MB`). Fixed UTF-8 byte slicing in `apply_redundant_widen.py` (`TOTAL=2664, BAD=0` across all remaining spans).
2. **Full `packages/genz/src` Expansion**:
    - Unwrapped **`1,401`** redundant `integers.widen*` spans across **`677`** `.zx` files in `packages/genz/src/`, preserving all width-changing arithmetic calls (`widen(x) + 1`, etc.), pruning **`196`** unused `std:integer` imports, and adjusting `7` captured-left binary sites (`alias_offsets.zx`, `scope.zx`, `fields.zx`, `exclusive.zx` ×2, `arms.zx`, `contributions.zx`, `outputs.zx`) so the frozen `w298-stage3` bootstrapper compiles all sources cleanly.
3. **Post-Wave 6-Manifest Census (`collect_widen_report.py` with `w302-stage1`)**:
    - **`pkgs`**: `0` files / `0` spans (`0`)
    - **`lint`**: `0` files / `0` spans (`0`)
    - **`core`**: `0` files / `0` spans (`0`)
    - **`genz`**: `677` files / `1,401` spans -> **`0` files / `0` spans** (`-677` files, `-1,401` spans!)
    - **`compiler`**: `558` files / `1,232` spans (queued for Wave 303)
    - **`cli`**: `23` files / `31` spans (queued after `compiler`)
    - **Total**: `1,258` files / `2,664` spans -> **`581` files / `1,263` spans**.

## 3. Verification

- **`w302-stage1` Build & `smoke_stage1.py` (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.22s, max_rss=253MB, bin=11.31MB`** (`-0.07 MB` vs `w301-stage1`, `infer=5023ms, emit=4302ms, write=279ms`, `9,858` modules, **`STAGE1_SMOKE=PASS`**).
- **6-Manifest Ownership Audit (`w302-stage1`, `ZXC_CHECK_OWNERSHIP=1`)**:
    - `main`, `execution`, `io`, `host`, `cli`, `pkgs`: all **`[ownership-audit] total=0`**.
- **7-Manifest Unreferenced Hard Gate (`report_unreferenced.py --bin w302-stage1 --fail-on-findings`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`** (`exit 0`).
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`, `install`), `packages/pkgs` (`zig build`): **`exit 0`**.
    - `packages/test` **12 suites** (`test-integer-widening`, `test-shortcut-lint`, `test-ownership-contracts`, `test-rx-inference`, `test-rx-union-switch`, `test-rx-state-app`, `test-module-graphs`, `test-verification`, `test-hardware-resources`, `test-types-sharding`, `test-ergonomics`, and `test-arena` [`ReleaseSafe`]): **`12/12` passed (`exit 0`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final.json>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final.json>` (`AUDIT=PASS`, `PROD_ZIG NET=0`, `unref_repo=0f/0e`).
