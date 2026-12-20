# Plan 541: `DX-1` Completion + `DX-4` + `DX-5` + `DX-6(1)`

> Status: Done
> Base `stage0`: `.zig-cache/verification-tmp/w540-stage3/bin/zxc-bootstrap` (`12.85 MB`, `13,471,776 B`, SHA-256 `062892a28029f9ad307b1acbe86233f56ed27ed72fb5fa67568365901d352609`)

## Goals & Constraints

- Clear all remaining 37 user-facing `"Store"` diagnostic messages in `packages/compiler/src/` (`DX-1` completion).
- Fix `genz` writable-buffer capacity diagnostics (`MissingCapacity`), empty-list `[]` `Knowledge.All` -> `Knowledge.UniqueDeferred`, and `loop_copy`/`assume_capacity` flag alignment (`DX-4`).
- Add official documentation code-example compile-drift regression test (`DX-5`).
- Explicitly handle `Kind.Atomic`, `Kind.AlignedSlice`, and `Kind.PageRegion` across 8 `genz` analysis files (`DX-6(1)`).
- Gate: `--diagnosis-gate` (`AUDIT=PASS POW=EXEMPT(diagnosis)`), `unref == 0`, `REPO_RULES=PASS`, `format.mjs --check`, steady-state `smoke_stage1.py <= 12.0s` & `<= 1200 MB` RSS.

## Disjoint Parallel Tracks (`Workspace="inherit"`, NO `zig build` in subagents)

### Track 1 — `DX-1` Completion: Clear All Remaining 37 `"Store"` Diagnostic Strings

- **Owns**:
    - `packages/compiler/src/zx/analysis/analyzer/stores/{binding,read,slot,write_slot}.zx`
    - `packages/compiler/src/zx/analysis/analyzer/expressions/tasks/captures.zx`
    - `packages/compiler/src/zx/analysis/publication/entry/const.zx`
    - `packages/compiler/src/zx/frontend/parser/header/signature.zx`
    - `packages/compiler/src/rx/analysis/call/{issue,compiled_issue}.zx`
    - `packages/compiler/src/rx/analysis/flow_compile.zig`
    - `packages/compiler/src/rx/analysis/project/declarations/select.rx`
    - `packages/compiler/src/rx/analysis/project/mixed/callees/const.zx`
    - `packages/compiler/src/rx/analysis/project/prepare/flow/const.zx`
    - `packages/compiler/src/rx/analysis/project/source_graph/collect.zig`
    - `packages/compiler/src/rx/analysis/project/source_graph/construct/const.zx`
    - `packages/compiler/src/rx/analysis/project/source_graph/references/registered/const.zx`
    - `packages/compiler/src/rx/analysis/store/access/const.zx`
    - `packages/compiler/src/rx/analysis/store/references/const.zx`
    - `packages/compiler/src/rx/schema/attribute/diagnostic.zx`
    - `packages/compiler/src/rx/schema/module/check.zx`
    - `packages/compiler/src/verification/execution/program/prepare.rx`
    - `packages/compiler/src/verification/graph/const.zx`
- [x] Replace all remaining user-facing `"Store"` diagnostic string literals with `"State"` wording (leaving internal identifiers/facades/enum names untouched).
- [x] Report any affected test assertions in `packages/test/` for main-executor syncing.

### Track 2 — `DX-4` + `DX-6(1)`: `genz` Capacity/Diagnostic Fixes & System-Kind Exhaustiveness

- **Owns**:
    - `packages/genz/src/analysis/loop_copy/`
    - `packages/genz/src/analysis/uniqueness/function/levels/visit/resolve.zx`
    - `packages/genz/src/analysis/collections/workflow/assume_capacity.zx`
    - `packages/genz/src/analysis/state/{roots,has_list,small_value_table}.zx`
    - `packages/genz/src/analysis/state/borrowing/{collect,eligible_non_atomic,select,select_fixpoint}.zx`
    - `packages/genz/src/analysis/iteration/supported.zx`
- [x] Adjusted per `test-standard-resources` feedback: keep `resolve.zx:122-126` empty list `[]` at `Knowledge.All` so MUST-lattice `meet([], Array.withCapacity(n))` stays headered+unique for guarded lazy-init buffers in `std:{csv,json,zlib}`; add bounded `loop_copy/is_empty_list.zx` and compute `localBindings` in `collect_body.zx` whenever `AppendAssumeCapacity`/`AppendSliceAssumeCapacity` is present to reject definitely-empty `[]` appends with `MissingCapacity`.
- [x] Add `ConflictReason.MissingCapacity`, align `classify_expr.zx` flags with `assume_capacity.zx`, update `inspect_expr.zx`, `format.zx`, and `assume_capacity.zx` fallback messages (and append `missing_capacity` to `genz/src/zx/render.zig:13`).
- [x] Explicitly handle `Kind.Atomic`, `Kind.AlignedSlice`, and `Kind.PageRegion` in all 8 `genz` files above.

### Track 3 — `DX-5`: Official Documentation Code-Example Compile-Drift Regression Test

- **Owns**:
    - `packages/test/tests/ergonomics/doc_examples_drift_test.ts` (new)
- [x] Build `node:test` script validating standalone ` ```zx ` / ` ```rx ` blocks in `packages/skills/**/*.md` and `docs/{zx,rx}_design_doc.md` via `zxc check` (and `zxc lint --no-comments` on quick-reference/convention docs).
- [x] Run against `packages/cli/zig-out/bin/zxc` and report exact count + any real doc drift found.

## Serial Integration & Verification (Main Executor)

- [x] Kill all 3 subagents after completion; wire `test-doc-examples` and `test-dx46` (`dx46_capacity_exhaustiveness_test.zig`) into `packages/test/build.zig`; fix 5 stale doc examples and 7 test assertions (6 `"Store"` + 1 indexing message in `native/references/analysis/rejection_test.zig:17`).
- [x] Clean 3-stage fixed point (`w541-stage1 == w541-stage2 == w541-stage3`, SHA-256 `d8f6268fb2de735e8a7df186ad76bf57cad50925a65a0636a0830944af1446f5`) + 4 isolated `smoke_stage1.py` runs (3/3 steady-state PASS `11.16–11.19s / 419–420 MB`).
- [x] Full regressions (including `test-dx46` 4/4, `test-doc-examples` 28/28, `test-standard-resources` HTTP 70/70 & stdio 50/50 & `zlib`/`json`/`csv`, `test-state` 119/119, `test-rx-inference`, `test-native-references-{library,analysis}`), `unref == 0`, `format.mjs --check`, `REPO_RULES=PASS`, `AUDIT=PASS --diagnosis-gate`.
- [x] Promote `w541-stage3`, mark `DX-1`, `DX-4`, `DX-5` `[x]` in `docs/todos_self_hosted.md` (`DX-6` stays `[ ]` pending part `(2)`), write `wave-541.md` & `HANDOFF.md`, commit `feat(...)` & push.
