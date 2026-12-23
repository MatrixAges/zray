# Plan 594: Separate `interface_digest` and `body_digest` in Semantic and Generation Caches (`BT-11a`)

## Scope & Goal

Implement the first half of `BT-11` (`docs/todos_self_hosted.md` line 158) using three strictly disjoint parallel subagent tracks (`Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`), then build, test, benchmark, and push serially (`BT-11b` precompiled `std.zxcir` + `--no-std-bundle` follows in Plan 595, after which `[x] BT-11` is ticked):

1. **Track 594A — Semantic cache & compiled library interface-only fingerprints**:
    - Exclude compiled-library body IR (`roots`, `symbols`, `expressions`, `control`, `contracts`) from `compiled_context_digest`.
    - Compute structural `interface_digest` (type-ID-independent structural hash of exports, constants, members, stores, and function signature/mode/ownership/external — ignoring body-local types and body IR) and `body_digest` (`root`, `symbols`, `expressions`, `control`, `contracts`) on `Artifact.Module`, wire through `ArtifactExtract`, bump `ZXCM` marker `zxc.module.v8` -> `zxc.module.v9` in `semantic_cache/binary/`, `codec.zig`, `artifact.zig`, and `artifact/surface.zig`.
2. **Track 594B — Backend Zig generation cache dual fingerprints**:
    - Split `backends/zig/fingerprint/` (`unit/function_key.rx`, `unit/entry.rx`, `unit/request/{digest.rx,model.zx,identity.zx}`) into `interface_digest` + `body_digest` + combined `digest` and expose `[32]u8` `interface_digest` / `body_digest` on `GenerationCache.Identity` in `backends/zig/cache.zig`.
3. **Track 594C — Regression tests (`semantic_cache`, `cache_codec`, `module_generation`)**:
    - Update `zxc.module.v8` marker expectations to `zxc.module.v9` and add tests proving helper body/local-type edits preserve `interface_digest`, `compiled_context_digest`, and caller generation keys while signature/exported-type edits invalidate `interface_digest`.

## Concurrent Disjoint Tracks (`invoke_subagent`, `Gemini Hydrogen (High)`, `Workspace="inherit"`)

- [x] **Track 594A (`--owns`: `packages/compiler/src/zx/modules/semantic_cache/{fingerprint/,binary/{model.zx,encode_module.zx,decode_module.zx,decode.rx},envelope/const.zx,codec.zig}`, `packages/compiler/src/zx/modules/artifact/{materializing/{model.zx,materialize.rx},surface.zig}`, `packages/compiler/src/zx/modules/artifact.zig`)**:
    - Bumped `compiled_libraries_domain` to `"ZXCM compiled libraries v2"` and added `module_interface_domain` / `module_body_domain` in `semantic_cache/fingerprint/const.zx`.
    - Removed body IR from `library_parts.zx` & `library_functions.zx`; added structural bounded `hash_type.zx` + `module_digests.zx` (with `module_member.zx`, `module_external.zx`), and wired `interface_digest` / `body_digest` into `materialize.rx`, `ZXCM` (`zxc.module.v9`), `artifact.zig`, `surface.zig`, and `codec.zig`.
- [x] **Track 594B (`--owns`: `packages/compiler/src/backends/zig/fingerprint/{const.zx,unit/model.zx,unit/function_key.rx,unit/entry.rx,unit/request/{model.zx,identity.zx,digest.rx},unit/dual_digest.zx,unit/types_body_digest.zx}`, `packages/compiler/src/backends/zig/{cache.zig,modules.zig}`)**:
    - Split `function_key.rx`, `entry.rx`, `digest.rx`, and `identity.zx` into `interface_digest`, `body_digest`, and combined `digest`; exposed `GenerationCache.Identity` and `OpenedBatch` / `identify` in `cache.zig` / `modules.zig` (`<= +34` net lines per Zig file).
- [x] **Track 594C (`--owns`: `packages/test/tests/incremental/semantic_cache/{project_test.zig,fixture.zig}`, `packages/test/tests/incremental/cache_codec/{roundtrip_test.zig,invalid_test.zig}`, `packages/test/tests/incremental/module_generation/{cache_test.zig,fixture.zig}`)**:
    - Updated/verified `ZXCM` codec roundtrip tests and added dual-digest tests across `semantic_cache` (`helper` body/local-type edits, signature edits, `.zxcir` library body-only edits), `cache_codec`, and `module_generation`.

## Verification Checklist

- [x] `packages/compiler` `zig build test` + `bootstrap-stage -Doptimize=ReleaseSmall` PASS (20s cached test/build after final `modules.zig` edit, `-Dstage0=...`)
- [x] 3× isolated `scripts/smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap` PASS (`wall=11.21s/11.30s/11.36s`, median `11.30s <= 11.40s`, `max_rss=466/447/442MB << 1200MB`, `bin=14.41MB`, `STAGE1_SMOKE=PASS`)
- [x] `packages/cli` `zig build` + `zig build test` PASS (22s)
- [x] `packages/test` `test-semantic-cache`, `test-cache-codec`, `test-module-generation`, and `test-ownership-contracts` PASS (1m49s)
- [x] `./packages/cli/zig-out/bin/zxc lint`, `npm run format:check`, `npm run test:rules` (56/56), `check_repo_rules.py --base HEAD --check-serve`, and `audit_wave.py --base HEAD --wave-gate --check-serve` (`AUDIT=PASS PLAN=OK`, `MAX_SINGLE=+34 <= 50`, `SEED_NET=+0`) PASS
