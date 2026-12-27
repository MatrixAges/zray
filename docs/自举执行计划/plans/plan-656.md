# Plan 656: `[x] MP-2a` ZX `import prefix` & RX `<Prefix>` Syntax, Schema, and Shared Local Prefix Expansion

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, 3 strictly disjoint tracks), `AR-31` strict separation (ZERO edits under `skills/blood-as-teacher/`), ZERO new syntax (`import prefix` / `<Prefix>` / `~scope/pkg` / `..N/` / `^dir/`) in self-hosting `.zx`/`.rx` until `MP-3` promotes `stage0`.
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w654-stage3/bin/zxc-bootstrap` (`14,950,224 B` / `14.26 MiB`, `SHA-256 e1c2baf2bc8a0f62a63109763ac4f6891264ac3ec0dfab285cdf91b14d57918a`)

## Shared Cross-Track Contract

- `packages/core/src/ast.zig` & `packages/core/src/syntax.zig`:
    - `ast.Prefix = struct { name: Name, path: []const u8, span: source.Span };`, `Program.prefixes: []const Prefix = &.{},`.
    - `Header.Prefix = ast.Prefix;`, `Header.Native.prefixCount() usize`, `Header.Native.prefixAt(usize) Prefix`.
- `packages/compiler/src/zx/frontend/module_result.zig`:
    - `HeaderView(Storage).prefixCount() usize`, `prefixAt(usize) ast.Prefix`.
- `packages/compiler/src/zx/modules/path/expand/local.zx` (re-exported by `path/expand/index.zx` & `path/index.zx`, exposed via `generated_frontend_modules_facade` op `ExpandLocalPrefix` / `expand_local_prefix`):
    - `LocalPrefix = { name: string, target: string }` (`name` without `@`).
    - `LocalExpandKind { Unchanged, Expanded, Invalid }`, `LocalMode { Validate, Expand }`.
    - `LocalRequest = { mode: LocalMode, path: string, local_prefixes: LocalPrefix[], pkg_prefixes: PathPrefix[] }`.
    - `LocalOutput = { kind: LocalExpandKind, path: string, issue?: string, bad_index?: u64 }`.

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`Core + ZX Parser & Shared Local Prefix Expander`)

**`--owns`**: `packages/core/src/ast.zig`, `packages/core/src/syntax.zig`, `packages/compiler/src/zx/frontend/lexer/`, `packages/compiler/src/zx/frontend/parser/`, `packages/compiler/src/zx/frontend/parse.zig`, `packages/compiler/src/zx/frontend/module_result.zig`, `packages/compiler/src/zx/modules/path/`, `packages/compiler/src/zx/modules/facade/`

- [x] Add `"prefix"` to `packages/compiler/src/zx/frontend/lexer/contextual_words.json` and run `generate_keywords.py --no-format` (then format generated lexer `.zx`).
- [x] Update `packages/compiler/src/zx/frontend/parser/imports/{model,initial,begin,reference,step,finish,index}.zx` with `Phase.PrefixCandidate`, `Prefix`, `Control.{is_prefix, prefix_name}`, and `State.prefixes` while preserving `import prefix from "./prefix"` compatibility and rejecting `import type prefix` and `export prefix`.
- [x] Thread `prefixes: Prefix[]` through `parser/program/`, `parser/syntax/{model,retention/model,retention/program,native/program,native/inspect}.zx`, `zx/frontend/{parse.zig,module_result.zig}`, `rx/analysis/state_hooks/ast_lower/build_listener_ast.zx`, and `packages/core/src/{ast.zig,syntax.zig}`.
- [x] Implement pure ZX `packages/compiler/src/zx/modules/path/expand/local.zx` (`<= 360L`, zero comments) handling `LocalMode.Validate` (name charset, duplicate local name, `prefix-shadow-conflict`, protocol/backslash/empty/chaining rejection) and `LocalMode.Expand` (`@<name>/<subpath>` pre-classification rewrite), re-export from `path/expand/index.zx` & `path/index.zx`, and wire `ExpandLocalPrefix` into `packages/compiler/src/zx/modules/facade/`.
- [x] Format/lint modified `.zx`/`.rx` files and `zig ast-check` modified `.zig` files (NO `zig build`).

### Track 2 (`ZX/RX Resolution, RX <Prefix> Schema/Flow/SourceGraph & Build Loader`)

**`--owns`**: `packages/compiler/src/zx/modules/project.zig`, `packages/compiler/src/zx/modules/project/`, `packages/compiler/src/rx/`, `packages/compiler/build/`, `packages/cli/src/cli/sources.zig`

- [x] Wire `validateLocalPrefixes` and `expandLocalPrefix` into `project/target/host.zig`, `project/load/host.zig` (including 0-import modules), `project/execution/delivery/frame.zig`, `project.zig` (`resolveModuleReferenceWithPrefixes`), and `packages/cli/src/cli/sources.zig`.
- [x] Register RX `<Prefix as="..." from="..." />` across `rx/schema/{execution/{const,index,model,tag},tree/validate/{admit_child,spec},attribute/{model,reference_input,reference,diagnostic},tree/node_attributes,module/check}.zx`, `rx/steps.zig`, and `rx/dependency_graph/flow/{project,body_event}.zx`.
- [x] Extract & validate RX `<Prefix>` in `rx/modules.zig` and `rx/analysis/project/source_graph/collect.zig`, wire `local_prefixes` into `rx/dependency_graph/edge/` and `rx/analysis/project/source_graph/{references,imports}/` (supporting cross-package targets & `<Call fn="@p/ops.normalize" />` dot-member syntax).
- [x] Update `packages/compiler/build/source_graph/{scan,root,resolve}.zig` for per-file `import prefix` / `<Prefix>` scanning and pre-classification expansion.
- [x] Format/lint modified `.zx`/`.rx` files and `zig ast-check` modified `.zig` files (NO `zig build`).

### Track 3 (`MP-2a Tests`)

**`--owns`**: `packages/test/`

- [x] Create `packages/test/tests/modules/mp2_local_prefixes_test.zig` and register `test-mp2-prefixes` in `packages/test/build.zig` (with `.strip = if (optimize == .safe or optimize == .fast) true else null`) covering ZX `import prefix` (file + package targets, `import prefix from "./prefix"` compatibility, negatives incl. 0-import validation), RX `<Prefix>` (`^dir/`, `@pkg/`, `..N/`, `<pkg>/`, `~scope/pkg/`, `<Call fn="@p/ops.normalize" />`, schema/shadow/chaining negatives), and module identity uniqueness.
- [x] Run `zig ast-check` and `git diff --check` (NO `zig build`).

## Orchestrator Serial Verification & Closeout Checklist

- [x] Kill all 3 subagents on completion; integrate any glue; run `packages/pkgs` (`ReleaseSmall`), `packages/compiler` (`zig build test -Doptimize=ReleaseSmall`), `packages/cli` (`zig build test -Doptimize=ReleaseSmall`), and root `./zig-out/bin/zxc` (`ReleaseFast`).
- [x] Run `packages/test` suites (`--max-rss-mb 12288`): `test-mp2-prefixes` (`6/6`), `test-mp1-paths` (`5/5`), `test-zx-import-order`, `test-package-manifest`, `test-configuration-formatting`.
- [x] Build monolithic `ReleaseSmall` `w656-stage1` (`-Dgenerated-partitions=0`, `--max-rss-mb 12288`) and run 3x idle `smoke_stage1.py --bin .../w656-stage1/bin/zxc-bootstrap` (`<= 12s`, flat `~252 MB`, `ast_check=PASS`).
- [x] Check `docs/behavior_health_diagnosis.md`, update `plan-656.md`, write `wave-656.md`, update `HANDOFF.md` (point Next Queue to `MP-2b`), run `audit_wave.py`, `check_repo_rules.py`, `test_repo_rules.py`, `git diff --check`, clean `w656-stage1`, commit & push.
