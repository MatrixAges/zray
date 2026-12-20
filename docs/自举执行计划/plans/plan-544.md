# Wave 544 Plan: `DX-6(2)` + `M1` + Full `FS-3` Migration Under `--wave-gate` (`>= 3,000` Real Prod `.rx`/`.zx` Lines)

> Gate type: `--wave-gate` (responds to `docs/behavior_health_diagnosis.md` `2026-12-20 08:21` — strictly enforce `>= 3,000` production `.rx`/`.zx` added lines and `>= 1,500` effective lines with zero padding; merge `DX-9` & `CB-cold-copy` into `docs/todos_self_hosted.md`; use `copy(x)` instead of `empty_*.concat(x).value`).
> Concurrency: `CODEX_DELEGATION=off`, 3 strictly disjoint `invoke_subagent` (`TypeName="self"`, `Model="inherit"`, `Workspace="inherit"`) tracks. Zero subagent `zig build` or pathless `zxc format --write`.

## Completed Phase 1: `DX-6(2)` Dead-Code Removal & `M1` `std:sys/*` Binding Closure

- [x] Revise `docs/todos_self_hosted.md` (`DX-6` gateway-codec boundary moved to `FS-5`).
- [x] Track 1: Delete dead `packages/napi/src/{root,read,write,value}.zig` (336L), migrate `packages/napi/src/declarations.zig` (159L) to pure ZX under `packages/genz/src/analysis/host/node/napi/declarations/`, delete unused `packages/core/src/utf8.zig` (173L) & `core_utf8_test.zig`.
- [x] Track 2: Delete dead `std:sys/compress` (51L) & `sys_crypto.sha256`, decouple `sys/crypto.zig`, add streaming BLAKE3, migrate `std:random` & `std:log` to pure-ZX source capability modules.
- [x] Track 3: Decouple `std:sys/{io,process,http}` from legacy `../{fs,http,child_process,process,time}`, fix `readFile` `max_bytes +| 1`, add 14 missing `fs` primitives + `spawnSync*` + one-shot `http.request` + `std:sys/context` + `std:sys/os`.
- [x] Wire shared files, expand `fs2d_privileged_bindings_test.zig`, verify `w544-stage1 == w544-stage2 == w544-stage3` (`71ae96cd...`, `12.88 MB`), all targeted tests green (`fs2d` 12/12, `fs3a`, `napi-*`, `utf`, `gateway-reactor`, `state` 119/119, `state-runtime` 33/33, `dx123`, `dx46`, `doc-examples`, `standard-resources -j1`).

## Step A: Diagnosis Compliance (Main Agent)

- [x] Merge `DX-9` and `CB-cold-copy` verbatim into `docs/todos_self_hosted.md`.
- [x] Replace `empty_out.concat(header_text.bytes).value` with `copy(header_text.bytes)` in `packages/genz/src/analysis/host/node/napi/declarations/render.zx`.

## Step B: Parallel `FS-3` Pure-ZX Source Module Implementation (3 Disjoint Tracks)

- [x] Track 3A (`packages/std/src/{os_std,time_std,crypto_blake3}/**`, `packages/std/src/sys/os.zig`): Implement pure-ZX `std:os`, `std:time`, `std:crypto/blake3`; port `Dispatcher`, `probeCallCount()`, `SimdTier`, `simdTier()` into `sys/os.zig`.
- [x] Track 3B (`packages/std/src/{process_std,child_process_std}/**`): Implement pure-ZX `std:process` (with `std:utf` validation for `*Text`) and `std:child_process` (with pure-ZX validation for command/args/env).
- [x] Track 3C (`packages/std/src/{fs_std,http_std}/**`): Implement pure-ZX `std:fs` (all 25 `Fs` methods, `std:utf` validation, `unlinkIfExists`) and `std:http` (option/header validation + full redirect loop via `std:url` over one-shot `std:sys/http.request` + `Request` capability/hook).

## Step C: Two-Step Bootstrap Cutover & Physical Legacy Zig Deletion (Main Agent)

- [x] Switch `std:{os,time,crypto/blake3,process,child_process,fs,http}` to `"kind": "source"` in `packages/std/modules.json`, add to `bundle_bootstrap.z` (`packages/compiler/build/standard.zig`) & `cache_identity.zig`, guard `standard_types.zig` for transition build.
- [x] Build `w544-fs3-stage1` using `w544-stage3`.
- [x] Physically `git rm` all legacy `packages/std/src/{fs,http,child_process,process,process_stdio,time,os,crypto/blake3}` `.zig` files and `interfaces/*.d.zx`.
- [x] Split `packages/std/src/sys/{io,process,http}.zig` into focused submodules matching moved legacy files so every retained `.zig` stays `<= +50` net under `git diff -M` (trimmed duplicate error sets; max single Zig net gain `+25`).
- [x] Clean `packages/std/src/root.zig`, `packages/compiler/build/standard_types.zig`, `packages/cli/build/standard.zig` (fixed `anytype` `param_types.?` UB on `mkdir`/`readFilePrefix`), and FMV recognition (`simd_tier_call.zx` + `inline/plan.zx`).

## Step E: Deep Audit Remediation (3 Disjoint Parallel Tracks — Fixes Across Past 5 Commits + Working Tree)

- [x] Track E1 (`packages/core/src/ast.zig`, `packages/compiler/**`, `packages/genz/src/analysis/{state/has_list,fmv/simd_tier_call,inline/plan}.zx`):
    - Canonical root-independent `"std:"` nominal origin for bundled source `std:*` modules + preserve unscoped in `compiled/loading/origins.zx` (fixes `.zxcir` `Fs` `expected Object, got Object`).
    - Match capability nominal origin / deduplicate canonical `std/src/...` methods in `analyzer/capability/find_method.zx`.
    - Fix `source_capabilities` conflict check by underlying `fn_id` instead of local `target_index` (fixes `bddbbc4fb` regression).
    - Permit non-task `$lref.` `StoreGet` inside callbacks in `ir/canonical/scopes/expression.zx` (fixes Debug `use_ref_test.zig:1001`).
    - Wire `hook: bool` on `ast.Declaration` in `.native` parse mode (`ast.zig`, `parse.zig`, `resolve.zig`).
    - Fix `genz` `has_list.zx` `AlignedSlice` traversal, clean dead `capability_kw` in native parser, add `"capability"`/`"hook"` to `unreferenced/scan_exports.zx`, add `main`/`io` fallbacks for `std:sys/crypto` in `standard_types.zig`, cover `os_std/simd_tier.zx::simdTier` & transitive void wrappers in FMV/inliner, include `std:sys/*` in `generate_types.zig` `--standard-abi`.
- [x] Track E2 (`packages/std/src/request_context.zig`, `packages/std/interfaces/sys/{crypto,http,io}.d.zx`, `packages/std/src/{crypto_blake3,fs_std,http_std}/**`, `packages/std/src/sys/{http,http_request,os}.zig`):
    - Fix `http_std/{advance_redirect,validate_url}.zx` short-circuit narrowing (`host.isNull || host.isEmpty`), restore empty URL `InvalidFormat`, bad port `InvalidPort`, redirect `Location` `@` credential rejection, total redirect timeout budget via `sysIo.monotonicNs()` (inlined in exported `redirect`), and redirect 3xx body draining via optional `discard_redirect_body?: bool` in `sys/http.d.zx` + `http_request.zig`; export `pub const transport` in `sys/http.zig`.
    - Remove dead `http_api` & `requestHeaders` from `request_context.zig`.
    - Move pure `blake3(allocator, data)` out of `capability SysCrypto` to top-level `export declare function` in `interfaces/sys/crypto.d.zx` and update `crypto_blake3/hash.zx`.
    - Fix `fs_std/write_text.zx` path validation precedence; deduplicate `sys/os.zig:290-308`.
- [x] Track E3 (`packages/test/build/{standard_fs,http,process_context,process_stdio,child_input,child_process}.zig`, `packages/test/tests/standard/resources/**`, `packages/test/tests/ergonomics/{fs2d_privileged_bindings_test.zig,doc_examples_drift_test.ts}`):
    - Override `sys.os.platform` in `path/test_standard.zig`.
    - Fix `crypto_test.zig` `crypto.blake3` refs and restore full RFC 4122 `randomUuidV4` test coverage via `crypto_zx`.
    - Migrate `fs`, `http`, `child_process`, `child_input`, `process`, `stdio` resource test fixtures/builds from deleted `standard.{fs,http,child_process,process}` to `standard.sys.*` / compiled pure-ZX `std:*` harnesses without weakening any assertion.
    - Strengthen `fs2d_privileged_bindings_test.zig` assertions (`blake3` exact hex, `PathAlreadyExists`, portable command) and fix `doc_examples_drift_test.ts:20` TS union type.

## Step D: Fixed Point, Full Verification, `--wave-gate` Audit & Closeout

- [x] Rebuild 3-stage bit-exact fixed point (`w544-stage1 == w544-stage2 == w544-stage3`, SHA-256 `62f92f65c1f56b8c54448842ad7cd8681239a1bd62e68369b63a0df6794e940e`, `12.97 MB`) and `packages/cli` (`zxc` with `-j2`).
- [x] Run ALL regression suites (`state` 119/119 Debug, `state-runtime` 33/33, `fs2d` 12/12, `fs3a` 7/7, `dx123`, `dx46`, `doc-examples`, `standard-path`, `standard-fs` 7 suites, `http` 4 Zig + 70 runtime, `process-context`, `process-stdio` 2 Zig + 50 runtime, `child-input`, `child-process`, `standard-rand` 5/5 FMV, `standard-utf`, `napi-protocol`, `napi-bindings`, `gateway-reactor`, `standard-resources` 19/19, `standard-runtime`, `process-entry` 46/46, `standard-cli`).
- [x] Run `node scripts/format.mjs` + `--check`, targeted `zxc lint` (0 errors), `check_repo_rules.py` (`REPO_RULES=PASS`), isolated `smoke_stage1.py` (4/4 PASS: `11.17–11.29s / 423–424 MB / 12.97 MB`).
- [x] Verify `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin ...` reports `AUDIT=PASS POW=PASS` (`prod_add=+4085`, `eff=+2062`, `PROD_ZIG NET=-1105`, `MAX_SINGLE=+34`, `unref_repo=0f/0e`).
- [x] Pin `w544-stage3` in `.cleanup-keep`, update `todos_self_hosted.md` (`DX-6`, `M1`, `FS-3`, `FS-4` 轨 2, `DX-9`, `DX-10`, `CB-cold-copy`), check off `plan-544.md`, write `wave-544.md` & `HANDOFF.md`, commit `feat(...)` & push.
