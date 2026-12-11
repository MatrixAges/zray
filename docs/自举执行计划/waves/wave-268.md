# Wave 268: Char & Byte-String Literals, Inclusive Range Patterns, `switch` Constant Folding, and `string -> u8[]` Coercion (`docs/zx_union_switch_literals_find_plan.md` Part C2)

- **Date**: 2026-12-11
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with `w268-stage1` (`10.94 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Implemented **Part C2** of `docs/zx_union_switch_literals_find_plan.md` with **zero new IR `ExpressionKind` or `StatementKind`**, zero `packages/genz` edits, ASCII `'a'` char literals (`u8`), zero-copy `b"..."` byte string literals (`u8[]` via `UnaryOperator.StringBytes`), unidirectional zero-copy `string -> u8[]` coercion, compile-time constant folding in `switch`/`match` patterns, and inclusive constant-endpoint range patterns `lo..hi` across `match`, statement `switch`, and loop/lambda `switch` while maintaining `stage0` compatibility across all self-hosted sources.

## 1. Key Changes

1. **Lexer, Literal Decoders & RX Boundaries (`packages/core` & `packages/compiler/src/{zx/frontend,rx/syntax}/`)**:
    - Added `Char` (`'a'` ASCII `0–127`, escapes `\'` `\"` `\\` `\n` `\r` `\t` `\xNN`), `ByteString` (`b"..."`), `Symbol.Range` (`..`), and template interpolation brace modes across `token_model.zx`, `token_kind.zx`, `legacy_kind.zx`, `syntax.zig`, `parse.zig`, and `rx/syntax/boundary/`.
    - Created `lexer/char.zx` and `char_literal/decode.zx`, and extended `string_literal/decoded_bytes.zx` with `\xNN` hex decoding.
2. **Parser, AST Mirrors, Lint Shapes & RX Leaf Inference (`packages/{compiler,lint,core}/`)**:
    - Added `ExprKind.{Char,ByteString,Range}`, `match_range.zx`, `syntax/program/view/expression.zx`, `module_result.zig`, `core/src/ast.zig`, and `lint/src/syntax/{atom,expression_shape,style/children,style/simple}.zx`.
    - Updated `rx/analysis/inference/expr/{leaf/leaf_prepare.zx,eval_node_leaf.rx}` for `Char` (`u8`) and `ByteString` (`u8[]`).
3. **ZX Analyzer, Zero-Copy Coercion & Range Patterns (`packages/compiler/src/zx/analysis/analyzer/` & `backends/zig/`)**:
    - Implemented `'a'` (`u8`) lowering, `b"..."` UTF-8 validation + `UnaryOperator.StringBytes` lowering (`expressions/byte_string.zx`), unidirectional `string -> u8[]` zero-copy coercion in `coerce.zx` (with ternary branch hint guard for `b"..." : "..."` in `hints/conditional.zx`).
    - Implemented constant-endpoint range pattern checks (`selection/{interval_model,fold_constant,check_interval,range_condition,bind_subject}.zx` with `-0`/`0` normalized overlap detection) and wired inclusive `lo..hi` dispatch across all 3 selection sites: `match` expressions (`matching/{fold_arm,range_step,range_finish}.zx`), statement `switch` (`traversal/selection/{range_step,range_tail,range_bind,range_finish}.zx`), and loop/lambda `switch` (`scopes/selection/{range_step,range_finish}.zx`), bumping Zig fingerprint `v104 -> v105`.
4. **Tests & Design Docs**:
    - Added `packages/test/tests/language/literals_patterns_test.zig` (`test-literals-patterns`, 5/5 runtime + negative diagnostic suites) in `packages/test/build.zig`.
    - Updated `docs/zx_design_doc.md` §6.1, `docs/zx_match设计.md`, `docs/zx_union_switch_literals_find_plan.md` §7, `docs/todos_self_hosted.md`, `docs/perf_rss_100x_diagnosis.md`, and `docs/自举执行计划/HANDOFF.md`.

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w268-stage1`)**: `wall=10.89s, max_rss=294MB, bin=10.94MB` (`infer 4884ms, emit 4027ms, write 271ms`), `STAGE1_SMOKE=PASS`.
- **Tier 1 Regression Matrix (`-Dstage0=w268-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `zig build test-literals-patterns test-rx-union-switch test-rx-inference test-ergonomics test-integer-widening test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app test-match-module-types` -> `exit 0` (`0` failures, `0` leaks).
    - `packages/compiler`: `zig build test-rx test` -> `exit 0`.
    - `packages/cli`: `zig build test test-stores` & `zig build` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
- **Diff & Rule Audits**:
    - `总 Zig 净删行`: `+8` net production Zig lines (`+9 / -1`; test suite adds `literals_patterns_test.zig` + `build.zig` step).
    - `单文件最大 Zig 净增`: `+3` lines (`packages/compiler/src/zx/frontend/module_result.zig` & `packages/core/src/ast.zig`, `<= 50` cap).
    - `seed Zig 净变`: `0`.
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS`.
