# Plan 600: `MVS-1` + `MVS-2` — `mut` Syntax, Core IR, RX Guard, Formatting, and Exclusivity Checker

- **Target Spec**: `docs/zx_mut_mutable_value_semantics_plan.md` (`MVS-1`, `MVS-2`)
- **User Surface & Internal Naming Update (2026-12-24 — CONFIRMED)**: User finalized the surface keyword as **`mut`** (replacing `inout`), Map slot fallback as **`mut bucket = s.m.get(k) ?? []`** (reusing `??`, no `default` keyword), call-site `E2` as **Scale A**, AND explicitly directed that ALL filenames, directories, AST/IR fields, compiler/lint/genz/test identifiers, and docs sync to `mut` (`is_mut`/`Mut*`/`mut_*`), leaving zero `inout` identifiers or filenames behind.
- **Pinned Stage0**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (strictly NO `mut` syntax usage in compiler/core/genz/lint/std `.zx`/`.rx` sources until `MVS-4` promotes a new `stage0`)

## Mutually Exclusive Parallel Tracks

| Phase         | Track A                                                                                                      | Track B                                                        | Track C                                                       |
| :------------ | :----------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------- | :------------------------------------------------------------ |
| **Phase 1**   | `packages/core/`                                                                                             | `packages/compiler/src/zx/frontend/`                           | `packages/lint/src/`, `packages/genz/src/`                    |
| **Phase 2**   | `packages/compiler/src/zx/ir/`, `zx/modules/`, `library/`, `backends/`                                       | `packages/compiler/src/zx/analysis/`, `zx/ownership/`          | `packages/compiler/src/rx/analysis/`, `packages/test/`        |
| **Phase 2.5** | `zx/frontend/`, `lint/src/`, `genz/.../scope/dispatch.zx`                                                    | `zx/analysis/` (`??`, Scale A, `E1..E4` wording)               | `rx/analysis/`, `packages/test/` (`E5`, Scale A & `??` tests) |
| **Phase 2.6** | `packages/core/`, `packages/genz/`, `packages/lint/`                                                         | `zx/{frontend,ir,modules,ownership}/`, `library/`, `backends/` | `zx/analysis/`, `rx/analysis/`, `packages/test/`              |
| **Phase 2.7** | `packages/genz/src/analysis/heap`                                                                            | —                                                              | —                                                             |
| **Phase 3**   | Main agent serial `(cd packages/... && zig build ...)`, `smoke_stage1.py`, docs, format/audit, commit & push | —                                                              | —                                                             |

## Checklist

- [x] Phase 1A..2.5: Surface `mut` syntax, `??` Map slot projection, Scale A forwarding, Core IR extension, RX `E5` guard, formatting, and exclusivity checker initial implementation.
- [x] Phase 2.6: Full codebase/filename/AST/IR/test/doc rename from `inout`/`Inout` -> `mut`/`Mut` (`is_mut`, `Mut*`, `mut_*`, `mut_check/`, `mut_test.zig`, `test-mut`) across 3 parallel tracks + fix `operands.zx` & `prefix_input.zx` + add fast-path early exit in `mut_check`.
- [x] Phase 2.7: Pure-ZX `packages/genz/src/analysis/heap/` speedup (precomputed `slot_counts` table, `Array.filled` + skip-disabled in `defs.zx`, O(1) exported + pre-indexed dirty-worklist fixpoint in `provenance.zx`) to establish safe `< 11.75s` idle `smoke_stage1.py` margin without touching `.zig`, plus add `DX-44` to `docs/todos_self_hosted.md` and run post-commit cache cleanup per `docs/behavior_health_diagnosis.md`.
- [x] Phase 3: Main-agent serial `(cd packages/... && zig build ...)` for `compiler`, `cli` (`std.zxcir`), `packages/test`, idle `smoke_stage1.py`, docs sync, format/rules/`--wave-gate` audit, commit (`feat(compiler): ...`) & push.
