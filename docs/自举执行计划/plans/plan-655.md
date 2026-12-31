# Plan 655: `[x] MP-1` Scoped Package `~scope/pkg`, `pkg.yaml` `prefixes`, and Shared `..N/` / `^<dir>/` / `@<prefix>/` Path Resolution

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, 3 strictly disjoint tracks), `AR-31` strict separation (ZERO edits under `skills/blood-as-teacher/`), ZERO new syntax in self-hosting `.zx`/`.rx` until `MP-3` promotes `stage0`.
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w654-stage3/bin/zxc-bootstrap` (`14,950,224 B` / `14.26 MiB`, `SHA-256 e1c2baf2bc8a0f62a63109763ac4f6891264ac3ec0dfab285cdf91b14d57918a`)

## Shared Cross-Track Contract

- `packages/compiler/src/zx/modules/package_scope.zig`: `pub const PathPrefix = struct { name: []const u8, target: []const u8 };`, `Scope.path_prefixes: []const PathPrefix = &.{}`, `ImportScope.pathPrefixes`.
- `packages/compiler/src/zx/modules/project.zig`: `Options.path_prefixes: []const PathPrefix = &.{}` and `pub const PathPrefix = package_scope.PathPrefix;`.
- `packages/cli/src/package/workspace/host.d.zx`: `export type YamlPathPrefix = { name: string, target: string }` and `ManifestData.prefixes: YamlPathPrefix[]`.
- Key format: `^@[a-zA-Z0-9_-]+$` (includes `@`); target format: non-empty normalized package-relative directory without leading/trailing `/`, `\`, or `.`/`..`.

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`Pkgs & CLI Manifest MP-1`)

**`--owns`**: `packages/pkgs/`, `packages/cli/src/package/`, `packages/cli/src/cli/configuration/same_manifest/`, `packages/cli/src/cli/project/scopes/`

- [x] Switch `packages/pkgs/src/metadata/name.zx` from `ascii_at` to `ascii_tilde` (`~scope/name`) and verify `workspace/specifier.zx` handles `workspace:~` / `workspace:~scope/b@^2.0.0`.
- [x] Update `packages/cli/src/package/manifest/decode/const.zx` (`bad_name` + prefix diagnostics), `host.d.zx` (`YamlPathPrefix` + `ManifestData.prefixes`), `schema/{const,model,field,index}.zx` (`prefixes_key = "prefixes"`, `Field.Prefixes`).
- [x] Add `decode/prefixes.zx` and `presentation/prefix.zx` (`<= 360L`), wire `prefixes` into `decode/{model,fields,own}.zx`, `presentation/render.zx`, `same_manifest/{prefixes.zx,same_manifest.zx}`, `project/scope/own.zx`, `cli/project.zig`, and `package/project.zig` (`Scope.path_prefixes`).
- [x] Format/lint modified `.zx`/`.rx` files and `zig ast-check` modified `.zig` files (NO `zig build`).

### Track 2 (`Compiler Shared Path Core & Build Loader MP-1`)

**`--owns`**: `packages/compiler/`, `packages/lint/src/imports/order/`, `packages/lint/src/policy/zx_boundary.zx`

- [x] Update `packages/compiler/src/zx/modules/specifier/check.zx` for `~scope/pkg`, `@<name>/<subpath>`, `^<dir>/<subpath>`, and `..N/<subpath>`.
- [x] Add pure ZX path expansion module `packages/compiler/src/zx/modules/path/expand/{model,dir_segments,named,numeric,ancestor,run,index}.zx` (`<= 360L` per file) handling `@<name>/`, `..N/` (bounds-checked against package root), and `^<dir>/` (with multi-segment ambiguity & missing diagnostics), plus `Reporter.failOwned` / arena-safe diagnostic duplication (`source.zig`, `target/host.zig`, `delivery/frame.zig`, `cli/sources.zig`, `collect.zig`).
- [x] Wire `PathPrefix`/`path_prefixes` and `expand` into ZX (`package_scope.zig`, `project.zig`, `target/{model,file,file/scoped,host.zig}`, `execution/delivery/frame.zig`), RX (`dependency_graph/edge/`, `source_graph/references/route/`, `rx/modules.zig`, `rx/analysis/project.zig`, `source_graph/{collect.zig,imports/classify.zx,imports/file.zx}`), and `packages/compiler/build/{generate_parser,generation_manifest,manifest_loader,shared_generation,resident/modules,source_graph/root,source_graph/resolve}.zig`.
- [x] Update `packages/lint/src/imports/order/category.zx` and `packages/lint/src/policy/zx_boundary.zx`, then format/lint modified `.zx`/`.rx` files and `zig ast-check` modified `.zig` files (NO `zig build`).

### Track 3 (`MP-1 Test Migration & New Path Tests`)

**`--owns`**: `packages/test/`

- [x] Migrate all `@scope/...` test files under `packages/test/tests/` to `~scope/...` (including UTF-8 sort expectation in `groups_test.zig`).
- [x] Add negative `@scope/sample` + positive/negative `prefixes:` manifest test cases in `package_manifest/{inspect_cases,inspect_test,init_cases}.ts`.
- [x] Add `packages/test/tests/modules/mp1_module_paths_test.zig` (registered as `test-mp1-paths` in `packages/test/build.zig` with `.strip = if (optimize == .safe or optimize == .fast) true else null`) covering `~scope/pkg`, `..N/`, `^<dir>/`, `@<prefix>/` in ZX & RX, and unique module identity across equivalent paths.
- [x] Run `zig ast-check` on modified/added `.zig` files and `git diff --check` (NO `zig build`).

## Orchestrator Serial Verification & Closeout Checklist

- [x] Kill all 3 subagents on completion; verify `zxc format --check`, `zxc lint`, `zig ast-check`, `git diff --check`, ZERO edits under `skills/blood-as-teacher/`.
- [x] Run `packages/pkgs`, `packages/compiler`, `packages/cli` tests + root `./zig-out/bin/zxc` (`ReleaseFast`) + `packages/test` suites (`test-mp1-paths`, `test-zx-import-order`, `test-package-manifest`, `test-package-lock-graphs`, `test-package-lock-parsing`, `test-package-index`, `test-compiled-packages`, `test-configuration-formatting`).
- [x] Build monolithic `ReleaseSmall` `w655-stage1` (`-Dgenerated-partitions=0`, `--max-rss-mb 12288`) and run 3x idle `smoke_stage1.py --bin .../w655-stage1/bin/zxc-bootstrap` (`<= 12s`, flat `~252 MB`, `ast_check=PASS`).
- [x] Update `plan-655.md`, `todos_self_hosted.md` (`[x] MP-1`), `zx_module_path_prefixes_plan.md` (`[x] MP-1`), `wave-655.md`, `HANDOFF.md`; run `audit_wave.py`, `check_repo_rules.py`, `test_repo_rules.py`; clean `w655-stage1`; commit & push.
