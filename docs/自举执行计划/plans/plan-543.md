# Plan 543: `DX-8` Private-Function Reserved-Name Lint/Diagnostics & Capability Sentinel Unification

> Status: Done
> Base `stage0`: `.zig-cache/verification-tmp/w542-stage3/bin/zxc-bootstrap` (`12.85 MB`, `13,471,824 B`, SHA-256 `c7946db0976e1638c145b8a3e0e456ef6d596acaf9de12a4071962e31d2b9872`)

## Goals & Constraints

- Enrich compiler private-function reserved parameter/function name diagnostics (`resolve_params.zx`, `resolve.zx`) and add matching front-end pre-checks in `packages/lint/src/syntax/style/header.zx` (`DX-8(1)`).
- Change `capability_enum_member` from `"capability"` to untypable internal sentinel `"#capability"` (auto-escaped as `@"#capability"` by `genz` `Action.Identifier`), align native `parser/native/capability.zx` onto `capability: true`, and unify all 3 capability type checks (`is_capability.zx`, `hooks.zx`, `source_capabilities/resolve.zx`) onto `is_capability.zx` (`DX-8(2)`).
- Gate: `--diagnosis-gate` (`AUDIT=PASS POW=EXEMPT(diagnosis)`), `PROD_ZIG <= 0`, `op_switch=+0`, `unref == 0`, `REPO_RULES=PASS`, `format.mjs --check`, steady-state `smoke_stage1.py <= 12.0s` & `<= 1200 MB` RSS.

## Disjoint Parallel Tracks (`Workspace="inherit"`, NO `zig build` in subagents)

### Track 1 — `DX-8(1a)`: Compiler Private-Function Reserved-Name Diagnostics

- **Owns**:
    - `packages/compiler/src/zx/analysis/analyzer/module/privates/resolve_params.zx`
    - `packages/compiler/src/zx/analysis/analyzer/module/privates/resolve.zx`
- [x] Replace `"invalid parameter name"` in `resolve_params.zx` with specific actionable messages for `in`, `_`, and `$*`.
- [x] Replace `"invalid private function name"` in `resolve.zx` with specific actionable messages for `$*` and reserved names (extracted `check_name.zx` so `resolve.zx` is 356 lines `<= 360`).

### Track 2 — `DX-8(1b)`: `zxc lint` Pre-Check for Private-Function Reserved Names

- **Owns**:
    - `packages/lint/src/syntax/style/header.zx`
- [x] Add reserved private-function name check (when `!fn_item.c_extern`) and reserved parameter name check in `privateFunctionIssue` matching Track 1 messages (`header.zx` 258 lines, zero new warnings).

### Track 3 — `DX-8(2)`: Eliminate `"capability"` Collision & Unify `is_capability.zx`

- **Owns**:
    - `packages/compiler/src/zx/modules/intrinsic/const.zx`
    - `packages/compiler/src/zx/frontend/parser/native/capability.zx`
    - `packages/compiler/src/zx/analysis/analyzer/capability/is_capability.zx`
    - `packages/compiler/src/zx/modules/native/interface/hooks.zx`
    - `packages/compiler/src/zx/modules/source_capabilities/{model,resolve}.zx`
    - `packages/compiler/src/zx/modules/source_capabilities.zig`
- [x] Change `capability_enum_member` to `"#capability"`.
- [x] Align `parser/native/capability.zx` onto `enumeration: false, capability: true, count: 0` (removing `kw_span` / `null` pushes).
- [x] Guard `entry.first < table.names.length` in `is_capability.zx`, reuse `is_capability.zx` in both `hooks.zx` and `source_capabilities/resolve.zx`, use `zx.ir.TypeTable.borrow` in `source_capabilities.zig`, and update 2 remaining hardcoded checks (`ref_init_imports/resolve.zx:213`, `local_ref_init/type_check.zx:38`).

## Serial Integration & Verification (Main Executor)

- [x] Kill all 3 subagents after completion; add regression tests for reserved `in` parameter (compiler + `zxc lint` in `dx123_diagnostics_test.zig`) and `export enum FakeCap { capability }` spoof rejection (`fs3a_source_capability_test.zig`).
- [x] Clean 3-stage fixed point (`w543-stage1 == w543-stage2 == w543-stage3`, SHA-256 `b3ee07c7440ce82a50b65363896594a925f685ff2d4302877ed7b4261d756e4a`) + 4/4 isolated `smoke_stage1.py` PASS (`11.18–11.62s / 418–420 MB`).
- [x] Verify `compiler`, `pkgs`, `cli`, Batch A (`test-fs3a` 0 leaks, `test-state` 119/119, `test-private-functions`, `test-dx123`, `test-dx46`, `test-doc-examples` 28/28, `test-zx-cancel-analysis`, `test-ergonomics`), Batch B (`test-fs2{b,c,d}`, `test-ownership-contracts`, `test-loop-string-copy`, `test-walk`, `test-generators-cursor`, `test-rx-text`, `test-toolchain` 8/8, `test-library-rx-boundary` 8/8, `test-zx-tasks-analysis`).
- [x] Run `unref == 0`, `format.mjs --check`, `REPO_RULES=PASS`, `AUDIT=PASS --diagnosis-gate`; promote `w543-stage3`, mark `DX-8` `[x]` in `docs/todos_self_hosted.md`, write `wave-543.md` & `HANDOFF.md`, commit `feat(...)` (ASCII) & push.
