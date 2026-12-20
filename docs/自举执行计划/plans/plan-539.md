# Plan 539: `FS-3a` Source-Implemented Capability Effect Modules (`export capability` & `export hook`)

> Status: Done
> Base `stage0`: `.zig-cache/verification-tmp/w538-stage3/bin/zxc-bootstrap` (`12.80 MB`, `13,422,016 B`, `11.12–11.17s` steady-state, `418–420 MB` RSS)

## Goals & Constraints

- Add first-principles compiler and lint support for `export capability <Cap> { m1, m2: localFn, ... }` and `export hook <useName>(): <Cap>` in `.zx` files using canonical `#__zx_cap_<Cap>__<member>` tags on `functions.files[fn_id]` (zero IR / `.zxcir` / `semantic_cache` binary format churn).
- Preserve 100% of existing native `.d.zx` capability semantics, `<Provider capability="...">` rewrite, effect sealing (`sys_*` -> public cap name), purity isolation, and capability-typed parameter dispatch.
- Record `zxc-bootstrap` binary size informatively (13 MB hard ceiling removed per user instruction) and keep steady-state `smoke_stage1.py <= 12.0s` and `<= 1200 MB` RSS.

## Disjoint Parallel Tracks (`Workspace="inherit"`, NO `zig build` in subagents)

### Track 1 — Frontend Parsing & Lint (`packages/compiler/src/zx/frontend/`, `packages/lint/`)

- **Owns**: `packages/compiler/src/zx/frontend/`, `packages/lint/`
- [x] Add `capability: bool` and `hook: bool` to `Declaration` and `DeclControl`, sync `initial.zx`, `begin.zx`, `publish.zx`, and all `Declaration` literals in `zx/frontend/`.
- [x] Parse `export capability <Cap> { m1, m2: localFn, ... }` (reject empty `{}`, reject payload syntax, accept keyword method names like `error`, store `(member, target)` span pairs in `members[]` with matching `null`s in `member_types[]`).
- [x] Parse `export hook <useName>(): <CapType>` (expect `(` `)` `:`, reuse `Phase.Value` type parser).
- [x] Guard `parse.zig`, `syntax/native/program.zx`, `syntax/program/order/formatting.zx`, `parser/program/header/initial.zx`, and update `packages/lint/src/syntax/style/header.zx` (`decl.hook ? NameKind.Callable : NameKind.TypeDecl`).

### Track 2 — Semantic Resolution, Publication, Effect Sealing & `<Provider>` (`zx/analysis/`, `zx/modules/`, `rx/analysis/`)

- **Owns**: `packages/compiler/src/zx/analysis/`, `packages/compiler/src/zx/modules/`, `packages/compiler/src/rx/analysis/`
- [x] Sync `capability: false, hook: false` on `Declaration` literals in `rx/analysis/` (`state_hooks/ast_lower/`).
- [x] Add `packages/compiler/src/zx/modules/intrinsic/parse_cap_tag.zx` and export `parseCapTag` from `intrinsic/index.zx`.
- [x] Treat `decl.capability` as a 1-member nominal `Kind.Enumeration` (`"capability"`) and skip type registration for `decl.hook` in `semantic/resolving/` & `analyzer/exports.zx`.
- [x] Implement `publishSourceCapabilitiesAndHooks` in `zx/modules/project/execution/body.zig` (publish `__zx_cap_<Cap>__<member>` and `.capabilityHook` members, tag `functions.files[fn_id]` with `#__zx_cap_...`, reject duplicates/multi-cap bindings/non-`use*`/non-cap hook return types, add `has_cap_or_hook` to `skip_cache`). Check `source_signature.zig` and update `artifact/roots/function_source.zx`.
- [x] Seal effects in `module/effects/infer_table.zx`, mark tagged functions effectful in `capability/has_effect.zx`, match `#__zx_cap_` suffix in `capability/find_method.zx`.
- [x] Thread `fn_files` through `cap_rewrite.zig`, `cap_rewrite_model.zx`, `cap_step_call.zx`, `validate_cap_provider.zx`, `collect_cap_methods.zx`; pass `stop_ids: eff.old_ids` into `cap_post_order.zx` / `plan_cap_clones.zx` so `<Provider>` atomically replaces source capability methods.

### Track 3 — `test-fs3a` End-to-End Positive & Negative Suite (`packages/test/`)

- **Owns**: `packages/test/`
- [x] Create `packages/test/tests/ergonomics/fs3a_source_capability_test.zig` and wire `test-fs3a` into `packages/test/build.zig` and `test_step`.
- [x] Cover 7 groups: namespace/named/keyword-aliased member, effect sealing (no `sys_io` leak), purity isolation, capability-typed params & `export hook`, `<Provider>` static monomorphization & negative mocks, negative syntax/semantic rejections, and `zxc format` sanity.

## Serial Integration & Verification (Main Executor)

- [x] Build `packages/compiler` and pass `test-fs3a`, `test-fs2d/c/b`, `test-ergonomics`, `test-ownership-contracts`, and existing state/provider tests.
- [x] Clean-cache 3-stage self-compile (`w539-stage1 -> w539-stage2 -> w539-stage3`, bit-exact `stage2 == stage3`, record binary size).
- [x] 4 isolated `smoke_stage1.py` runs (`<= 1200 MB`, `<= 12.0s`, 3+ steady-state PASS).
- [x] Full regressions (`compiler`, `pkgs`, `cli`, `test-fs3a/fs2d/fs2c/fs2b`, `ergonomics`, `ownership-contracts`, `toolchain`, state/provider tests, `test-standard-resources -j1 ReleaseSmall`), `unref == 0`, `format.mjs --check`, `REPO_RULES=PASS`, `audit_wave.py --base HEAD --diagnosis-gate --check-serve`.
- [x] Promote `w539-stage3`, remove `w539-stage{1,2}` & `w538-stage3`, write `wave-539.md` & `HANDOFF.md`, commit `feat(...)` & push.
