# Plan 660: `MP-5` Four-Package `pkg.yaml` `prefixes`, Deep `@/` & Same-Subsystem `^<dir>/` Slimming, and High-Density Local `prefix` Extraction

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, strictly disjoint `--owns`, NO `zig build` in subagents), `ZXC_RESIDENT_GENERATOR=0`, ZERO edits under `skills/blood-as-teacher/`.
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w659-stage3/bin/zxc-bootstrap` (`14,983,136 B` / `14.29 MiB`, `SHA-256 ece25a8c3a29086e4bf11527d91b583bf195be10473562ae86a5c26c70cf8a8f`)

## Phase 0: Four-Package `pkg.yaml` `prefixes`, Build & CLI Infrastructure

- [x] Create `packages/compiler/pkg.yaml`, `packages/genz/pkg.yaml`, `packages/lint/pkg.yaml`, and add `prefixes:` to `packages/cli/build/pkg.yaml` (disjoint keys across `compiler`/`genz`/`lint`).
- [x] Wire `bootstrap_path_prefixes` into `packages/compiler/build/parser.zig` (`formatPackageYaml` + `source_graph.Graph.indexWithPrefixes`) and `prefixes:` into `packages/compiler/build/report_unreferenced.zig` (`buildTestEntriesManifest`).
- [x] Support `build/pkg.yaml` fallback + `secondary` lookup for `packages/cli` in `packages/cli/src/cli/lint/policy/{alias_roots,resolve_target}.zx` and `packages/cli/src/cli/inspect/manifest.zx`.
- [x] Rebuild `packages/compiler` tests, `packages/cli` tests, `packages/cli` `ReleaseFast`, and root `ReleaseFast`, then snapshot `mp5-before/out` using `w659-stage3`.

## Phase 1: Parallel Path Migration & Local Prefix Extraction (3 Disjoint Tracks)

- [x] **Track 1 (`Compiler Prefix Migrator`, `--owns`: `packages/compiler/src/`)**: migrate deep `@/` paths to unambiguous same-subsystem `^<dir>/...` or `@<prefix>/...`, extract local `import prefix` / `<Prefix>` in high-density files (`>=3` repeats of deep `>=3`-seg `>=24`-char prefix), format & pass `zxc lint --no-comments`.
- [x] **Track 2 (`Genz Prefix Migrator`, `--owns`: `packages/genz/src/`)**: migrate deep `>=3`-seg `@/` paths (preserving shallow 2-seg `@/ast/...`) to unambiguous `^<dir>/...` or `@<prefix>/...` (longest-target-first `@lower` before `@expr_analysis`), extract local prefixes in high-density files, format & pass `zxc lint --no-comments`.
- [x] **Track 3 (`CLI & Lint Prefix Migrator`, `--owns`: `packages/cli/src/`, `packages/lint/src/`)**: migrate deep `>=3`-seg `@/` paths to `^<dir>/...` or `@<prefix>/...` (honoring `cli/build/source.zig` mapped dirs), extract local prefixes in high-density files, format & pass `zxc lint --no-comments`.

## Phase 2: Byte-Identical `.zig`, `w660-stage1` Smoke, Full Tests & Gates

- [x] Kill all 3 subagents cleanly; verify `mp5-before` vs `mp5-after` has 0 diff outside `.zxc-*` and `BODY DIFF COUNT: 0` across all 6,542 generated `mod_*` functions.
- [x] Build monolithic `ReleaseSmall` `w660-stage1` (`-Dgenerated-partitions=0`) and pass 3x idle `smoke_stage1.py` (`<= 12s`, flat RSS, `ast_check=PASS`).
- [x] Pass `packages/pkgs`, `packages/compiler` tests, `packages/cli` tests/`ReleaseFast`, root `ReleaseFast`, `packages/test` (`test-mp1-paths`, `test-mp2-prefixes`, `test-zx-import-order`, `test-rx-formatting`, `mp2_prefixes_lint_test.ts`, `barrel_test.ts`), and `zxc lint` on all 4 `pkg.yaml` manifests.
- [x] Check `docs/behavior_health_diagnosis.md`, check off `plan-660.md` and `[x] MP-5`, write `wave-660.md`, update `HANDOFF.md` (`Next Queue -> MP-6`), pass `audit_wave.py --wave-gate --unreferenced-bin .../w660-stage1/bin/zxc-bootstrap` (`unref == 0`), `check_repo_rules.py`, `test_repo_rules.py`, `git diff --check`, remove `w660-stage1`, commit & push.
