# Plan 584 — `BT-5` Supply-Chain Package Capability Firewall & Transitive `grants`

- **Target Todo**: `[ ] BT-5` in [docs/todos_self_hosted.md](../../todos_self_hosted.md) (detailed spec in [docs/blood_as_teacher.md](../../blood_as_teacher.md#L150-L178))
- **Gate Mode**: `--diagnosis-gate` (compiler/CLI/package-manager language security feature; zero Zig migration padding, thin Zig host glue `<= 50` lines per file, all core logic in pure ZX/RX)
- **Pinned Stage0**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (unchanged; zero syntax changes)

## Shared Cross-Track Contracts (Pinned Before Dispatch)

### 1. Canonical 8 Capability Names

`fs`, `http`, `process`, `child_process`, `time`, `random`, `log`, `c_ffi`.

### 2. `packages/cli/src/package/workspace/host.d.zx`

```zx
export type YamlDependency = {
    name: string,
    requirement: string,
    caps?: string[],
    allow_ffi?: bool
}

export type YamlGrant = {
    via: string[],
    caps: string[],
    allow_ffi: bool
}
```

`ManifestData` adds `grants: YamlGrant[]`.

### 3. `packages/compiler/src/zx/modules/package_scope.zig`

```zig
pub const Scope = struct {
    trust: PackageTrust = .user,
    root: []const u8,
    packages: []const Package,
    native_interfaces: []const interface.Native = &.{},
    externals: []const interface.External = &.{},
    external: bool = false,
    package_name: []const u8 = "",
    allowed_caps: []const []const u8 = &.{},
    allow_ffi: bool = false,
    via_chain: []const []const u8 = &.{},
};
```

### 4. Attribution & Fail-Closed Diagnostics

- Workspace local packages (`external == false`) keep existing boundaries.
- External archive packages (`external == true`) default to `allowed_caps = []`, `allow_ffi = false`. Any `caps`, `allow_ffi`, or `grants` declared inside an external package's own `pkg.yaml` are ignored.
- Authoritative policy comes ONLY from the entry package's `pkg.yaml` (`dependencies` + `dev_dependencies` + `grants`) plus (when distinct and local) the workspace root `pkg.yaml`'s `grants`.
- A `grant: { via: [v0, ..., vk], caps, allow_ffi }` applies to external scope `S` iff `vk == S.package_name` AND there is a directed dependency chain `owner -> v0 -> ... -> vk == S` in the resolved graph.
- `allow_ffi` is enabled if `allow_ffi: true` OR `"c_ffi"` is in `caps`.
- Unauthorized FFI manifest declarations (`native_interfaces`, `externals`, `native_modules`, `libraries`) on an external scope with `allow_ffi == false` fail closed during project loading with a clear diagnostic + pasteable YAML snippet.
- Static compiler firewall computes reachable functions from entry/exports/store initializers/listeners, attributes capabilities strictly within each external package scope (NOT propagating across distinct external package boundaries so `grants` on transitive dep `B` never falsely blame `A`), handles both source packages and compiled `.zxcir` libraries (`library:<len>:<instance>:...`), and fails closed with code `capability` + exact `via` chain + pasteable YAML snippet.

## Parallel Disjoint Tracks

- [x] **Track 584A — Manifest Schema, Decoder, Presentation & `same_manifest`**
    - `--owns`: `packages/cli/src/package/workspace/host.d.zx`, `packages/cli/src/package/manifest`, `packages/cli/src/cli/configuration/same_manifest`
    - Support both string shorthand (`csv: ^1.0.0`) and mapping form (`{ version, caps?, allow_ffi? }`) in `dependencies` / `dev_dependencies`, plus top-level `grants: [{ via, caps?, allow_ffi? }]`.
    - Validate the 8 canonical capability names and non-empty valid package name chains in `via`.
    - Keep `presentation/dependency.zx` 100% backwards-compatible for shorthand deps (emit `caps` / `allow_ffi` only when present), emit `grants` in `presentation/render.zx`, update `decode/own.zx` and `same_manifest/` so `zxc format pkg.yaml` preserves full semantics.

- [x] **Track 584B — Resolved Graph Firewall Policy & External FFI Manifest Admission**
    - `--owns`: `packages/cli/src/package/project`, `packages/cli/src/package/project.zig`, `packages/cli/src/cli/project.zig`, `packages/cli/src/cli/project/scopes`
    - Track per-scope `external` flag (`row.member.is_null` in `scope/graph.zx`) and `package_name` (`manifest.name`), plus shortest `via_chain` and resolved `allowed_caps` / `allow_ffi` from authoritative local manifests only (pure ZX under `packages/cli/src/package/project/scope/firewall/`).
    - Bridge policy fields from `project_result` into `compiler.project.PackageScope` in `packages/cli/src/package/project.zig`.
    - Update default `Config` literal in `packages/cli/src/cli/project.zig` (`.grants = &.{}`) and enforce fail-closed FFI manifest admission for external scopes (`external && !allow_ffi` with any `native_interfaces`/`externals`/`native_modules`/`libraries` -> clear diagnostic with `via` chain + pasteable YAML).

- [x] **Track 584C — Compiler Static Capability Firewall & `.zxcir` Export Effects**
    - `--owns`: `packages/compiler/src`
    - Add pinned firewall fields with safe defaults to `packages/compiler/src/zx/modules/package_scope.zig`.
    - Implement pure ZX static capability firewall under `packages/compiler/src/rx/analysis/context/firewall/` (plus pure ZX `.zxcir` export capability extraction `packages/compiler/src/library/interface/effects.zx`) and register `CapabilityFirewall` in `packages/compiler/src/zx/modules/facade/` (`project_scope` group).
    - Add thin `<= 45`-line Zig bridge `packages/compiler/src/zx/modules/capability_firewall.zig` and wire into both `packages/compiler/src/zx/modules/project/execution/entry.zig` (pure `.zx` builds/checks) and `packages/compiler/src/rx/analysis/project/mixed.zig` (`.rx` builds/checks).
    - Map inferred effects cleanly: `fs` -> `fs`, `http`/`request` -> `http`, `process`/`env`/`signal` -> `process`, `child_process` -> `child_process`, `time`/`clock`/`deadline` -> `time`, `random` -> `random`, `log`/`logger` -> `log`, non-`std:` external -> `c_ffi`.

- [x] **Track 584D — E2E Supply-Chain Firewall, Manifest, Compiled `.zxcir` & Formatting Tests**
    - `--owns`: `packages/test/tests/package_manifest`, `packages/test/tests/package_install`, `packages/test/tests/compiled_packages`, `packages/test/build.zig`, `packages/test/build/compiled_packages.zig`, `packages/test/tests/formatting/configuration`
    - Add manifest inspect & validation cases (object dependency with `caps`/`allow_ffi`, `grants`, unknown capability rejected, missing `version` rejected, empty `via` rejected, unknown field rejected) + YAML format round-trip case.
    - Add E2E `packages/test/tests/package_install/capability_firewall_test.ts` (wired in `packages/test/build.zig`) covering:
        1. External package using `std:fs` blocked by default with pasteable YAML hint;
        2. Direct `caps: [fs]` unblocks and runs;
        3. Transitive `http_client -> tls_transport` (`std:fs`, `std:random`): blocked by default AND blocked even if `tls_transport` or `http_client` self-declares `grants`/`caps`; unblocked ONLY by root `grants: [{ via: [http_client, tls_transport], caps: [fs, random] }]` WITHOUT needing `fs`/`random` on `http_client`;
        4. Additional std capabilities (`std:time`, `std:log`, `std:process`, `std:child_process`, `std:http`);
        5. Unauthorized external FFI (`native_modules` / `externals` / `c:`) blocked unless `allow_ffi: true` (direct or via `grants`);
        6. Compiled `.zxcir` external package capability enforcement: pure export allowed under default `caps: []`, effectful (`std:fs`) export blocked unless granted `caps: [fs]`.

## Verification Plan (Main Orchestrator Serial)

1. `cd packages/compiler && zig build test`
2. `cd packages/cli && zig build && zig build test`
3. `cd packages/test && zig build test-package-manifest test-package-install test-compiled-packages test-configuration-formatting` (and exact step names verified in `packages/test/build.zig`)
4. `pnpm run test:rules`, `pnpm run format:check`, `zxc lint` on changed `.zx`/`.rx`, `check_repo_rules.py`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve`.
5. Tick `[x] BT-5` in `docs/todos_self_hosted.md`, write `docs/自举执行计划/waves/wave-584.md`, update `docs/自举执行计划/HANDOFF.md`, commit and push.
