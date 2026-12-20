# Plan 542: `DX-7` `errorEffects` Fix, Source Capability Deduplication & Cold-Build Check

> Status: Done
> Base `stage0`: `.zig-cache/verification-tmp/w541-stage3/bin/zxc-bootstrap` (`12.85 MB`, `13,471,808 B`, SHA-256 `d8f6268fb2de735e8a7df186ad76bf57cad50925a65a0636a0830944af1446f5`)

## Goals & Constraints

- Fix `packages/core/src/root.zig` (`errorEffects`) using `facade.DerefOne` to restore `test-zx-cancel-analysis` (`shape_test.zig`), and check `test-native-references-library` `ReleaseSafe` compile `SEGV` trigger (`DX-7(1)`).
- Replace `parse.zig` empty `.enumeration = &.{}` hack with `ast.Type.capability` / `NodeKind.Capability`, and deduplicate ~450L of `#__zx_cap_` & `export capability`/`export hook` Zig logic across `source_signature.zig`, `execution/body.zig`, and `mixed/zx.zig` into ONE pure-ZX resolver (`packages/compiler/src/zx/modules/source_capabilities/{model,resolve}.zx`) + ONE thin Zig adapter (`packages/compiler/src/zx/modules/source_capabilities.zig`) (`DX-7(2)`).
- Measure isolated idle cold build of `copy_bytes.rx --no-cache` and record `smoke_stage1.py` cold first-run breakdown (`DX-7(3)`).
- Gate: `--diagnosis-gate` (`AUDIT=PASS POW=EXEMPT(diagnosis)`), `PROD_ZIG` net negative, `unref == 0`, `REPO_RULES=PASS`, `format.mjs --check`, steady-state `smoke_stage1.py <= 12.0s` & `<= 1200 MB` RSS.

## Disjoint Parallel Tracks (`Workspace="inherit"`, NO `zig build` in subagents)

### Track 1 — `DX-7(1)`: `errorEffects` Fix + `ast.Type.capability` Cleanup

- **Owns**:
    - `packages/core/src/root.zig`
    - `packages/core/src/ast.zig`
    - `packages/compiler/src/zx/frontend/parse.zig`
    - `packages/compiler/src/zx/analysis/types/resolve.zig`
    - `packages/compiler/src/zx/analysis/semantic/resolving/source/{model,node,member}.zx`
- [x] Update `packages/core/src/root.zig` (`errorEffects`) with `facade.DerefOne` and pointer-aware call.
- [x] Append `capability,` at the end of `ast.Type` and `Capability` at the end of `NodeKind`; update `parse.zig`, `types/resolve.zig`, `resolving/source/node.zx`, and `resolving/source/member.zx`.

### Track 2 — `DX-7(2a)`: Pure-ZX Shared Source Capability Resolver + Facade + Thin Zig Adapter

- **Owns**:
    - `packages/compiler/src/zx/modules/source_capabilities/model.zx` (new)
    - `packages/compiler/src/zx/modules/source_capabilities/resolve.zx` (new)
    - `packages/compiler/src/zx/modules/source_capabilities.zig` (new)
    - `packages/compiler/src/zx/modules/facade/{operation.zx,semantic.zx,group_requests.zx,group.zx,dispatch/analysis_signature.rx}`
- [x] Implement `source_capabilities/{model,resolve,step_capability}.zx` validating `export capability`/`export hook`, duplicate members, `#__zx_cap_` tagging/conflicts, and capability return enum checks (split `step_capability.zx` to satisfy `zxc lint` 360-line limit & private-fn hint).
- [x] Wire `ResolveSourceCapabilities` (`resolve_source_capabilities`) into `facade/` and expose compact generic `source_capabilities.zig` (`publishBindings`/`publishSignatureMembers`, local `ArenaAllocator` for zero leaks, re-exported from `frontend.zig`).

### Track 3 — `DX-7(2b)`: Refactor 3 Duplicated Zig Call Sites to Use `source_capabilities.resolve`

- **Owns**:
    - `packages/compiler/src/zx/modules/source_signature.zig`
    - `packages/compiler/src/zx/modules/project/execution/body.zig`
    - `packages/compiler/src/rx/analysis/project/mixed/zx.zig`
- [x] Replace duplicated `publishSourceCapabilitiesAndHooksParsed` + helpers in all 3 files with ~10-line callers (`NET=-209` Zig lines, `op_switch=+0`).

## Serial Integration & Verification (Main Executor)

- [x] Kill all 3 subagents after completion; resolve `mixed/zx.zig` dual-module import via `frontend.source_capabilities`, fix `packages/skills/rx/编码约定.md:186,198` fence (`typescript` -> `zx` so prettier preserves double quotes).
- [x] Build clean 3-stage fixed point (`w542-stage1 == w542-stage2 == w542-stage3`, SHA-256 `c7946db0976e1638c145b8a3e0e456ef6d596acaf9de12a4071962e31d2b9872`) + 4/4 isolated `smoke_stage1.py` PASS (`11.21–11.57s / 418–421 MB`).
- [x] Verify `compiler`, `pkgs`, `cli`, `test-zx-cancel-analysis` (`ReleaseSafe` & `ReleaseSmall`), `test-fs3a` (7/7, 0 leaks), `test-dx46`, `test-doc-examples` (28/28), `test-dx123`, `test-private-functions`, `test-ergonomics`, `test-state` (119/119), Batch B, `test-native-references-library` `ReleaseSafe` SEGV probe (reproduced Zig 0.17.1 compiler SEGV with `-fstrip`), and Batch C (`ReleaseSmall -j1`).
- [x] Run isolated idle `copy_bytes.rx --no-cache` cold-build measurements (`18.97s`, `18.26s`, `530,432 B`).
- [x] Run `unref == 0`, `format.mjs --check`, `REPO_RULES=PASS`, `AUDIT=PASS --diagnosis-gate` (`PROD_ZIG=-209`, `op_switch=+0`); promote `w542-stage3`, mark `DX-7` `[x]` in `docs/todos_self_hosted.md`, write `wave-542.md` & `HANDOFF.md`, commit `feat(...)` & push.
