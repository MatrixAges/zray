# Plan 536: `FS-2c` C-ABI Export Declarations (`export extern "c"`) + `alias_borrowed` Perf Fix

> Status: Complete (`FS-2c` verified and promoted to `w536-stage3`)
> Spec: [docs/zx_fs2_system_cabi_plan.md](../../zx_fs2_system_cabi_plan.md) §`FS-2c`
> Base `stage0`: `.zig-cache/verification-tmp/w535-stage3/bin/zxc-bootstrap` (`12.75 MB`, `0.25 MB` headroom under `13.00 MB`)

## Goals & Budget Constraints

- Implement `export extern "c" fn/function`, `export extern "c" type` (C-layout `extern struct` preserving declaration field order), and `export extern "c" enum` (`enum(c_int)`) end-to-end with zero `RawCode` and zero string templates.
- Keep `generated_execution_genz_facade` untouched by emitting C-ABI export wrappers in a compact `packages/genz/src/zx/c_abi_exports.zig`.
- Replace the O(N_types) `source.types.kinds.some(...)` scan in `packages/genz/src/analysis/scope/bindings/alias_borrowed.zx` with an O(count) check to recover steady-state `smoke_stage1.py` headroom.
- Maintain `zxc-bootstrap <= 13.00 MB`, steady-state `smoke_stage1.py <= 12.0s`, RSS `<= 1200 MB`, `unref == 0`, zero new escapes.

## Disjoint Parallel Tracks (`Workspace="inherit"`, NO `zig build` in subagents)

### Track 1 — Core IR + Frontend Parser + Lint

- **Owns**: `packages/core/`, `packages/compiler/src/zx/frontend/`, `packages/lint/`
- [x] Add `ExportConvention`, `CExport`, and `c_exports: []const CExport = &.{}` in `packages/core/src/ir.zig`.
- [x] Export `c_abi_label_prefix = "extern:c:"` and allow `Kind.Object` with `extern:c:` label prefix in `packages/core/src/type_table/{const.zx,root.zig,retained.zx}`.
- [x] Parse contextual `extern "c"` on `export extern "c" type/enum` and `export extern "c" fn/function` (`declarations/`, `program/declarations/step.zx`, `program/private/`, `program/function.zx`, `syntax/model.zx`, retention, `module_result.zig`).
- [x] Reject payloads on `extern "c" enum`, generators/`throws` on `extern "c"` functions, and invalid calling conventions; allow C-ABI-only modules without `export default function`.
- [x] Update `packages/lint/src/` spacing/policy handling for `export extern "c"` declarations.

### Track 2 — Semantic Resolution + C-ABI Validation + Canonical IR + Artifact/TypeShard

- **Owns**: `packages/compiler/src/zx/analysis/`, `packages/compiler/src/zx/ir/`, `packages/compiler/src/zx/modules/artifact/type_builder/`, `packages/compiler/src/backends/zig/output/type_shards/`
- [x] Resolve `extern "c"` structs (`Kind.Object` with `extern:c:` label, declaration field order preserved, C-ABI field validation) and `extern "c"` enums (`Kind.Enumeration` with `extern:c:` label).
- [x] Preserve `extern:c:` labels in `constructing/normalize.zx`, `types/validation/{shape,children}.zx`, `merging/append_shell.zx`, `emit_types.zx`, and object literals/spreads (`objects/{finish,rebuild_level}.zx`).
- [x] Add `privates/c_abi_type.zx` and validate C-ABI params/returns/infallibility/borrowed-ref-return/no-generator in `privates/{model,resolve,prepare_one,append_one}.zx`.
- [x] Enable `module/privates.rx` and `module/check_unused.zx` for C-ABI-only modules (`type_only == true` with `c_exports`); publish `c_exports` onto `ir.Program`.
- [x] Validate `program.c_exports` in `packages/compiler/src/zx/ir/validate.zig`.
- [x] Handle `ExpressionsKind.ExternStructType` in `type_shards/source/push_expr.zx`.

### Track 3 — Genz Structured Emission + `alias_borrowed` Perf Fix + `test-fs2c`

- **Owns**: `packages/genz/`, `packages/test/`
- [x] Add `ExpressionsKind.ExternStructType` and `Token.ExternStructOpen` (`"extern struct {\n"`) in `node.zig`, `ast/`, `printer/`.
- [x] Emit `ExternStructType` for `extern:c:` `Kind.Object` and `enum(c_int)` (`enum_type_base`) for `extern:c:` `Kind.Enumeration` in `analysis/types/definitions/`; verify `analysis/names/` and include non-empty `Kind.Object` label in `uniqueness/identity/types/row.zx`.
- [x] Fix O(N_types) scan in `packages/genz/src/analysis/scope/bindings/alias_borrowed.zx`.
- [x] Add compact structured `packages/genz/src/zx/c_abi_exports.zig` and wire into `frame.zig:lowerPublic` (including `type_only` + `c_exports` handling).
- [x] Add `packages/test/tests/ergonomics/fs2c_cabi_export_test.zig` wired as `test-fs2c` in `packages/test/build.zig` (positive runtime ABI/layout/linkage/try-mapping/S3-ref tests + full negative compile-time tests).

## Serial Integration & Verification (Main Executor)

- [x] Build `packages/compiler` and pass `test-fs2c`, `test-fs2b`, `test-ergonomics`, `test-ownership-contracts`, `compiler`, `pkgs`, `cli`.
- [x] Clean-cache 3-stage bit-exact self-compile (`w536-stage1 -> w536-stage2 -> w536-stage3`, `stage2 == stage3`, `<= 13.00 MB`).
- [x] 3 consecutive isolated `smoke_stage1.py` (`<= 1200 MB`, `<= 12.0s`, `<= 13.00 MB`).
- [x] Regressions on `w536-stage3` (`test-fs2c`, `test-fs2b`, `test-ergonomics`, `test-ownership-contracts`, `test-toolchain`, `test-standard-resources -j1 -Doptimize=ReleaseSmall`), `unref == 0`, `format.mjs --check`, `REPO_RULES=PASS`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve`.
- [x] Promote `w536-stage3`, remove temporary stages, mark `FS-2c` `[x]`, write `wave-536.md` & `HANDOFF.md`, commit `feat(...)` & push.
