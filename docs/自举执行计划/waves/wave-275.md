# Wave 275: Ergonomics Wave C2 — E6 Syntax & Semantic Shortcut Property Lint (`--warn-shortcuts`)

- **Date**: 2026-12-11
- **Stage0 Used**: `w274-stage1` (`11.24 MB`, zero-copy `extra_functions`) -> validated with `w275-stage1` (`11.22 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented E6 Layer 1 syntax-level (`packages/lint/src/syntax/style/shortcut/*` + RX attribute hook in `packages/compiler/src/rx/analysis/expression.zig`) and Layer 2 semantic-level (`packages/lint/src/semantic/shortcut/*`) shortcut property lint rules behind non-blocking `--warn-shortcuts`, confirmed `main.json` peak RSS stays at **`298 MB`** (proving `-319 to -330 MB` reduction from pre-Wave 274 `617–628 MB`), verified `4/4` `test-shortcut-lint` + `12/12` existing `packages/test` suites + `compiler` + `cli` + `pkgs` + CLI E2E smoke, and closed Ergonomics Wave C `[x]`.

## 1. Key Changes

1. **Layer 1 Syntax-Level Shortcut Collector (`packages/lint/src/syntax/style/shortcut/*`, `facade/{model.zx,facade.rx}`, `packages/lint/src/source.zig`, `packages/compiler/src/rx/analysis/expression.zig`)**:
    - Implemented `shortcut/{model,const,slice_span,slice_call,tuple_index,null_check,empty_check,ordinal_slice,numeric_check,std_call,check_node,collect}.zx` + `entry.rx` covering 2-tuple mutating-method `.push`/`.pop`/`.splice`/`.append` `[0]`/`[1]` indexing, `== null`/`!= null` & coalesce defaults (`?? 0`, `?? ""`, `?? []`, `?? false`, `?? true`), `.length`/`.size == 0`/`!= 0`/`> 0` & `== ""` & `.length == 1`, bounds-checked ternaries (`ordinal_slice` / `slice_call` with `skip_children: true` preventing double-warnings on inner expressions), parity & zero/sign checks (`.isEven`, `.isOdd`, `.isZero`, `.isNotZero`, `.isPositive`, `.isNegative`), `std:{utils,float,math,string,bytes}` wrappers, and private function traversal.
    - Factored `collectValueAttributes` + `inline fn readAttribute` in `packages/compiler/src/rx/analysis/expression.zig` and exported `collectShortcuts`, inspecting both `fast_path` and regular RX attribute expressions without false positives.
    - Note for upcoming Wave D1: `packages/lint/src/syntax/style/shortcut/*.zx` uses `bytes.fromText("...")` for comparisons because `genz`'s `UnaryOperator.StringBytes` currently emits raw `[]const u8` rather than `zx.Slice(u8)`; fixing `genz`'s `StringBytes` lowering is queued next in Wave 276 prior to Wave D1.
2. **Layer 2 Semantic-Level Shortcut Collector (`packages/lint/src/semantic/shortcut/{model,collect}.zx`, `packages/lint/src/source.zig`)**:
    - Exposed `collectSemanticShortcuts` on `lint.source` over `zx.ir.ExpressionTable` + `zx.ir.TypeTable` (`zx.columns.view`, zero `@ptrCast`).
    - Checks `ExpressionKind.TupleField` with `source[end - 1] == ascii_close_bracket` (`']'`) so arbitrary tuple `[i]` indexing on 2–6 element tuples is flagged (`.value`/`.part` for 2-tuples, `.first`..`.sixth`/`.last` for 3–6 tuples) while `.value`/`.part`/`.first`..`.last`, tuple destructuring (`const [a, b] = pair`), non-nullable array indexing (`xs[0]`), and `!flag` have zero false positives.
3. **CLI `--warn-shortcuts` Integration & Tests (`packages/cli/src/`, `packages/test/tests/ergonomics/shortcut_lint_test.zig`)**:
    - Added `--warn-shortcuts` / `warn_shortcuts: bool` across `packages/cli/src/arguments/{const,initial,lint_options,model,options,scan}.zx` and `package/command/const.zx`, plus `packages/cli/src/cli/shortcuts.zig` (50 lines), `loop_copy.zig` (entry-function `program.expressions` inspection, `#private_fn` suffix stripping, `resolved_entry` deduplication), and `main.zig`.
    - Registered `test-shortcut-lint` in `packages/test/build.zig` with 4 comprehensive E2E/regression tests in `shortcut_lint_test.zig`.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w275-stage1`, `main.json`)**: **`wall=11.19s, max_rss=298MB, bin=11.22MB`** (`infer 5039ms, emit 4226ms, write 282ms`), **`STAGE1_SMOKE=PASS`** (down `-319 to -330 MB` from pre-Wave 274 `617–628 MB`).
- **Tier 1 Regression Matrix (`-Dstage0=w275-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `test-shortcut-lint` (`4/4` pass) + all 12 existing suites (`13/13` total, `0` leaks).
    - `packages/compiler`: `zig build test-rx test` -> **`exit 0`**.
    - `packages/cli`: `zig build` + `zig build test test-stores` -> **`exit 0`**.
    - `packages/pkgs`: `zig build` -> **`exit 0`**.
- **CLI E2E Smoke (`packages/cli/zig-out/bin/zxc`)**:
    - `zxc lint` (no flag): exit `0`, zero `warning[shortcut]:`.
    - `zxc lint --warn-shortcuts`: exit `0`, exact 3 Layer 1 warnings across `.zx` & `.rx`.
    - `zxc lint --semantic --warn-shortcuts <file.zx>`: exit `0`, Layer 1 + Layer 2 (`use .value instead of [0] on 2-tuple`), zero duplicates, zero false positives.
    - `zxc check <dir> --warn-shortcuts`: exit `0`, exact 4 warnings across `.rx` & `.zx`, zero duplicates.
- **Line & Rule Audits**:
    - `PROD_ZIG +178/-47 NET=+131`, `MAX_SINGLE=+50 <= 50`, `SEED_NET=0`, `unref=0`.
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`**.
