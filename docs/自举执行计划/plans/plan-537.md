# Plan 537: `FS-2d` Privileged Typed Zig Standard Library Bindings (`std:sys/*`) + Tier-2 `stage0` Promotion

> Status: Completed
> Spec: [docs/zx_fs2_system_cabi_plan.md](../../zx_fs2_system_cabi_plan.md) §`FS-2d`
> Base `stage0`: `.zig-cache/verification-tmp/w536-stage3/bin/zxc-bootstrap` (`12.80 MB`, `0.20 MB` headroom under `13.00 MB`)

## Goals & Budget Constraints

- Expose the 5 whitelisted Zig `std.*` domains (`io`, `http`, `crypto`, `compress`, `process`) as platform-independent `export declare capability` Effect Modules under `std:sys/{io,http,crypto,compress,process}` with zero `mutable_opaque`, zero `RawCode`, zero templates, and zero `zxc_abi` coupling.
- Enforce privileged caller-path access control (`std/src/` or `cli/src/`, no `..` traversal) in both compiler import delivery (`frame.zig`) and `zxc lint`.
- Register `sys_io`, `sys_http`, `sys_crypto`, `sys_compress`, `sys_process` in RX `<Provider>` `isKnownCapability`.
- Maintain `zxc-bootstrap <= 13.00 MB`, steady-state `smoke_stage1.py <= 12.0s`, RSS `<= 1200 MB`, `unref == 0`, zero new escapes.

## Disjoint Parallel Tracks (`Workspace="inherit"`, NO `zig build` in subagents)

### Track 1 — Privileged Typed Zig `std.*` Bindings & Interfaces

- **Owns**: `packages/std/`
- [x] Create `packages/std/interfaces/sys/{io,http,crypto,compress,process}.d.zx` (`export declare capability Sys{Io,Http,Crypto,Compress,Process}`).
- [x] Register `std:sys/{io,http,crypto,compress,process}` in `packages/std/modules.json`.
- [x] Create `packages/std/src/sys/{root,io,http,crypto,compress,process}.zig` (zero `@import("zxc_abi")`, OS differences hidden inside Zig bindings) and export `pub const sys = @import("sys/root.zig");` in `packages/std/src/root.zig`.

### Track 2 — Compiler Privilege Boundary + RX `<Provider>` Allowlist + Lint Alignment

- **Owns**: `packages/compiler/`, `packages/lint/`, `packages/cli/`
- [x] Add `isPrivilegedSpecifier`, `isPrivilegedCallerPath`, and `checkPrivilegedBinding` in `packages/compiler/src/zx/modules/project/execution/delivery/frame.zig` (guard both `deliver` and `resolveNativeExports` for `std:sys/*` and `zig:std*`). Check `rx/analysis/project/prepare.zig` for direct RX imports too.
- [x] Add `sys_io`, `sys_http`, `sys_crypto`, `sys_compress`, `sys_process` to `isKnownCapability` in `packages/compiler/src/rx/analysis/context/validate_cap_provider.zx`.
- [x] Align `packages/lint/src/policy/zx_boundary.zx` and `packages/cli/src/cli/lint/policy/fs_checks.zx` with the `std:sys/*` privilege boundary.
- [x] Exclude `std:sys/*` from synthetic non-privileged `standard.zx` generation in `packages/compiler/build/generate_types.zig`.

### Track 3 — `test-fs2d` Positive, Runtime, Effect, `<Provider>`, & Negative Suite

- **Owns**: `packages/test/`
- [x] Create `packages/test/tests/ergonomics/fs2d_privileged_bindings_test.zig` and wire `test-fs2d` (with `compiler` and `rx_analysis` deps) into `packages/test/build.zig`.
- [x] Cover runtime execution (`std:sys/io`, `std:sys/crypto`, `std:sys/compress`, `std:sys/process`), `std:sys/http` compile + effect inference, pure-function effect ban, RX `<Provider>` static monomorphization, and negative privilege-boundary rejections (non-system paths + `..` traversal + `zig:std/io` + `import type`).

## Serial Integration & Verification (Main Executor)

- [x] Build `packages/compiler` and pass `test-fs2d`, `test-fs2c`, `test-fs2b`, `test-ergonomics`, `test-ownership-contracts`, `compiler`, `pkgs`, `cli`.
- [x] Clean-cache 3-stage bit-exact self-compile (`w537-stage1 -> w537-stage2 -> w537-stage3`, `stage2 == stage3`, `<= 13.00 MB`).
- [x] 3 consecutive isolated steady-state `smoke_stage1.py` (`<= 1200 MB`, `<= 12.0s`, `<= 13.00 MB`).
- [x] Regressions on `w537-stage3` (`test-fs2d`, `test-fs2c`, `test-fs2b`, `test-ergonomics`, `test-ownership-contracts`, `test-toolchain`, `test-standard-resources -j1 -Doptimize=ReleaseSmall`), `unref == 0`, `format.mjs --check`, `REPO_RULES=PASS`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve`.
- [x] Promote `w537-stage3`, remove temp stages & `w536-stage3`, mark `FS-2d` & `FS-2` `[x]`, write `wave-537.md` & `HANDOFF.md`, commit `feat(...)` & push.
