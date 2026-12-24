# Plan 595: Indexed Binary `std.zxcir` (`ZXSB`) + Demand-Driven Subgraph Slicing (`BT-11b`)

## Scope & Goal

Complete the second half of `BT-11` (`docs/todos_self_hosted.md`) so precompiled `share/zxc/std.zxcir` uses a compact indexed binary container (`ZXSB`) with demand-driven `FunctionId`/`TypeId` subgraph slicing, zero redundant re-validation, `O(1)` content digest for `semantic_cache`, build-time transitive `deps_mask`, and comment/string-aware specifier scanning (`--no-std-bundle` fallback preserved):

1. **v1 Foundation (Implemented)**:
    - `"bundle": true` on 26 pure zero-capability std modules in `packages/std/modules.json`, `standard_sources` compiled skipping + `.system` scope preservation, deduplicated `std_bundle.build`, `share/zxc/std.zxcir` install/dist layout, `--no-std-bundle` CLI flags, and `packages/test/tests/std_bundle/{integrity_test.zig,runtime_test.ts}`.
2. **Track 595-V2-A — Pure-ZX `"ZXSB"` Binary Container, Subgraph Slicing, `prevalidated` Fast Path, and `precomputed_hash`**:
    - Re-export required helpers/types in `packages/compiler/src/zx/modules/semantic_cache/binary/index.zx`.
    - Implement `packages/compiler/src/zx/modules/compiled/binary/` (`const.zx`, `model.zx`, `collect_callees.zx`, `encode_exports.zx`, `decode_exports.zx`, `encode_fn_row.zx`, `encode.zx`, `header.zx`, `inspect.zx`, `open_frame.zx`, `decode_frames.zx`, `slice_functions.zx`, `collect_type_seeds.zx`, `slice_types.zx`, `rebuild_types.zx`, `remap_decoded.zx`, `decode.zx`, `index.zx`).
    - Wire `CompiledBinaryEncode`, `CompiledBinaryInspect`, and `CompiledBinaryDecode` in `packages/compiler/src/zx/modules/facade/{operation,cache,group,group_requests}.zx` + `dispatch/cache_semantic_binary.rx`.
    - Add `prevalidated: bool` to `compiled/model.zx` and fast validation bypass (running `validation/exports/name_index` only) in `compiled/plan.rx`.
    - Add `precomputed_hash?: u8[]` to `semantic_cache/fingerprint/model.zx` `LibraryInput` and use it in `compiled_context.zx`.
3. **Track 595-V2-B — Host Bindings (`deps_mask`, `compiled.Library` metadata, `library/binary/{encode,inspect,materialize,decode}.zig`)**:
    - Propagate transitive `deps_mask: u64` per `ModuleMeta` in `packages/compiler/build/standard.zig`.
    - Add `prevalidated: bool = false` and `content_digest: ?[32]u8 = null` to `compiled.Library` in `packages/compiler/src/zx/modules/compiled.zig` and pass them through `packages/compiler/src/zx/modules/compiled/host/input.zig`.
    - Add `packages/compiler/src/library/binary/{encode,inspect,materialize,decode}.zig` (`<= 48L` each) and wire `encodeBinary`, `writeBinaryFile`, `inspectBinary`, `decodeBinarySlice`, and auto-detect `"ZXSB"` in `packages/compiler/src/library/root.zig`.
4. **Track 595-V2-C — CLI Lazy Sliced Loader, Specifier Scanner, and Binary Bundle Tests**:
    - Switch `packages/cli/build/std_bundle/main.zig` to `writeBinaryFile`.
    - Add comment/string-aware `packages/cli/src/cli/std_bundle/scan.zig` (`<= 48L`) and `packages/cli/src/cli/std_bundle/lazy.zig` (`<= 48L`), update `packages/cli/src/cli/std_bundle/root.zig` (`<= 48L`) and `packages/cli/src/cli/library/inputs.zig`, and remove dead `ensureLoaded` in `packages/cli/src/cli/rx/load.zig`.
    - Expand `packages/test/tests/std_bundle/{integrity_test.zig,runtime_test.ts}` for `"ZXSB"` slicing assertions and comment/string `"std:"` non-trigger checks.

## Concurrent Disjoint Tracks (`invoke_subagent`, `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`)

- [x] **Track 595-V2-A (`--owns`: `packages/compiler/src/zx/modules/semantic_cache/binary/index.zx`, `packages/compiler/src/zx/modules/compiled/binary/**`, `packages/compiler/src/zx/modules/compiled/model.zx`, `packages/compiler/src/zx/modules/compiled/plan.rx`, `packages/compiler/src/zx/modules/semantic_cache/fingerprint/{model,compiled_context}.zx`, `packages/compiler/src/zx/modules/facade/{operation,cache,group,group_requests}.zx`, `packages/compiler/src/zx/modules/facade/dispatch/cache_semantic_binary.rx`)**
- [x] **Track 595-V2-B (`--owns`: `packages/compiler/build/standard.zig`, `packages/compiler/src/zx/modules/compiled.zig`, `packages/compiler/src/zx/modules/compiled/host/input.zig`, `packages/compiler/src/library/root.zig`, `packages/compiler/src/library/binary/{encode,inspect,materialize,decode}.zig`)**
- [x] **Track 595-V2-C (`--owns`: `packages/cli/build/std_bundle/main.zig`, `packages/cli/src/cli/library/inputs.zig`, `packages/cli/src/cli/std_bundle/{root,scan,lazy}.zig`, `packages/cli/src/cli/rx/load.zig`, `packages/test/tests/std_bundle/{integrity_test.zig,runtime_test.ts}`)**

## Verification Checklist

- [x] All prod `.zig` files strictly `<= +50` net lines vs `HEAD` (`MAX_SINGLE=+50 <= 50`)
- [x] `packages/compiler` `zig build test` + `bootstrap-stage -Doptimize=ReleaseSmall` PASS (with `-Dstage0=...`)
- [x] `packages/cli` `zig build install` (`zig-out/share/zxc/std.zxcir`) + `zig build test` PASS (with `-Dstage0=... -Dzig-archive=...`)
- [x] Root `zig build install` verifies `zig-out/share/zxc/std.zxcir`
- [x] `packages/test` `test-std-bundle`, `test-compiled-packages`, `test-semantic-cache`, `test-ownership-contracts`, and `test-library-codec` PASS (`test-semantic-lint` 11/12 + unrelated pre-existing `cli_help_test` `zxc test` README mismatch; `test-library-initializers` blocked by pre-existing `state_definitions` removal)
- [x] 3×/5× isolated cold-build `std.zxcir` vs `--no-std-bundle` strictly faster on `simple.zx check` (`184.6ms/56.3MiB` vs `283.5ms/67.1MiB`), 8-module `main.rx` (`17.21s` vs `18.73s`), and `pure.zx` (`17.0ms/36.6MiB` vs `55.9ms/39.2MiB`), with lower `zxc` RSS (`108.4MiB` vs `183.2MiB`) on small `main.rx`
- [x] 3× isolated `scripts/smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap` PASS (`11.38–11.50s / 439–460MB / 14.49MB`)
- [x] `zxc lint` (scoped 0 errors), `npm run format:check`, `npm run test:rules` (56/56), `check_repo_rules.py`, and `audit_wave.py --base HEAD --wave-gate --check-serve` PASS
- [x] Tick `[x] BT-11` in `docs/todos_self_hosted.md`, write `wave-595.md`, update `HANDOFF.md`, commit & push
