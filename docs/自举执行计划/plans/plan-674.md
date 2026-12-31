# Plan 674 (`JU-1`): `std:json` Compile-Time Single-Pass Zero-Copy Typed `decode` / `tryDecode` / `encode` / `encodePretty`

## Track A: Frontend Intrinsics, Target Type Inference, Core IR & Validation (`--owns`: `packages/core/interfaces/memory/function_descriptors.d.zx`, `packages/core/src/ir.zig`, `packages/core/src/expression_table/{model.zig,encode/system_op_kind.zx,decode/system_op_kind.zx}`, `packages/core/src/error_effects/expression/intrinsic.zx`, `packages/compiler/src/zx/modules/intrinsic/{const.zx,index.zx}`, `packages/compiler/src/zx/modules/{function_import.zig,binding/namespace_callable.zx,standard_sources.zig,source_signature.zig,project/execution/body.zig}`, `packages/compiler/src/zx/frontend/parser/body/grammar/pattern/close.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/{enter.zx,dispatch.zx,model.zx,utilities/}`, `packages/compiler/src/zx/analysis/analyzer/statements/{traversal/next.zx,scopes/next.zx}`, `packages/compiler/src/zx/ir/canonical/expressions/rules/system_op.zx`, `packages/compiler/src/zx/ownership/runtime/execute/expression/containers.zx`)

- [x] Append `SystemOpKind.{JsonDecode, JsonTryDecode, JsonEncode, JsonEncodePretty}` (`25..28`) across `packages/core` (`function_descriptors.d.zx`, `ir.zig`, `expression_table/model.zig`, `encode/system_op_kind.zx`, `decode/system_op_kind.zx`) and update `core/error_effects/expression/intrinsic.zx` with exact error bits and sorted error names.
- [x] Register `std:json` intrinsics `jsonDecode`/`jsonTryDecode`/`jsonEncode`/`jsonEncodePretty` (`34..37`) in `function_import.zig`, `modules/intrinsic/{const,index}.zx`, `modules/binding/namespace_callable.zx`, `modules/standard_sources.zig` (`isJsonEntry`), `modules/source_signature.zig`, and `modules/project/execution/body.zig`.
- [x] Enable bidirectional target-type propagation for `const [err, v]: [_, T] = try json.decode(s)` (and `T?`) across `pattern/close.zx`, `statements/{traversal,scopes}/next.zx`, `expressions/traversal/{enter,dispatch}.zx`, plus intrinsic call lowering & cycle-safe recursive type-closure validation (`utilities/json/`).
- [x] Update canonical IR validation (`ir/canonical/expressions/rules/system_op.zx`) and ownership (`ownership/runtime/execute/expression/containers.zx`) for all 4 `Json*` ops.

## Track B: `std:json` Pure-ZX Single-Pass Leaf Primitives (`--owns`: `packages/std/src/json/`)

- [x] Add `packages/std/src/json/stream/stop_at.zx` (8B SWAR + 16B SIMD single-pass boundary scanner returning `{ pos, byte, non_ascii }`).
- [x] Add `packages/std/src/json/stream/skip_value_at.zx` (iterative `[128]u8` zero-alloc RFC 8259 + UTF-8 value skipper accepting caller `depth` and enforcing `depth + s.depth >= 128`) and delegate `stream/skip_value.zx` to it.
- [x] Add `packages/std/src/json/stream/read_float64.zx`, tighten `packages/std/src/json/string/decode.zx` to `limit - start`, and export `streamStopAt`, `streamSkipValueAt`, `streamReadFloat64` from `stream/index.zx` & `json/index.zx` while preserving 100% existing exports.

## Track C: `genz` Structured AST Single-Pass JSON Codec Generator (`--owns`: `packages/genz/src/analysis/json_codec/`, `packages/genz/src/ast/builder/{model,merge_bundle,merge_expressions,merge_extra_payload}.zx`, `packages/genz/src/analysis/types/definitions/{build.rx,bundle_model.zx,runtime_needs.zx,json_codec.rx,json_codec_origin.zx}`, `packages/genz/src/analysis/expressions/system_op/{emit,json_codec}.zx`, `packages/genz/src/analysis/uniqueness/order/expression_allocates.zx`)

- [x] Extend `ast/builder` with `JsonCodecExtra`/`JsonCodecChunk` (including `arms: Arms` rebasing and `return_value`/`selection_*`/`catch_scope_*`) and wire `json_codec.rx`, `json_codec_origin.zx`, `runtime_needs.zx` (bit 27), and `build.rx`.
- [x] Implement program reachability scan in `analysis/json_codec/` to collect deduplicated `TypeId` sets for `decode`/`tryDecode`/`encode`/`encodePretty` transitively across `TypeTable` (with cycle guard and `JsonValue` detection).
- [x] Implement `__zx_rt.json` leaf primitives and per-`TypeId` deduplicated structured-AST codecs:
    - Struct decode: 4-layer Blood `onepass.blood` algorithm (Layer 1 zero-rewind declaration-order `readInt(u64/u32, .little)` XOR-OR prefix; Layer 2 `switch (klen)` length jump table + unchecked word match, ZERO `FieldMatcher` / ZERO linear `eql`; Layer 3 `<= 64` unboxed locals + `j_bools` + `j_seen`/`req_mask` + `JsonTypeGroup` merged decode arms; `> 64` bitmap array fallback).
    - Unit enum & tagged union (`JsonValue` dynamic escape hatch + unit/payload variants via `switch (len)` + word match), `T[]`, Tuple, `Map<string, V>` (with `UmbraStr`), `T?`, and `[256]u8`-stack fast-path `encode` / `encodePretty`.
- [x] Lower `SystemOpKind.{JsonDecode, JsonTryDecode, JsonEncode, JsonEncodePretty}` in `expressions/system_op/{emit,json_codec}.zx` and mark allocating in `expression_allocates.zx`.

## Integration, Pilot-First Inspection & Verification

- [x] Rebuild `./zig-out/bin/zxc` (`ReleaseFast`), inspect `--emit-zig` output on a pilot fixture (`Event[]`, nested struct, optional, enum, tagged union, `Map<string, u64>`, `JsonValue`), confirming `readInt` XOR prefix matching, `switch (klen)` jump tables, `JsonTypeGroup` merged arms, and zero `FieldMatcher`/linear `eql`.
- [x] Add & run comprehensive `typed_pilot_test.zig` (under `ZXC_RT_SCRUB=1` + `CountingAllocator` zero-string-alloc assertion) alongside `packages/compiler` tests, `test-standard-json`, `test-ownership-contracts`, and monolithic `ReleaseSmall` `stage1` `smoke_stage1.py`.
- [x] Update `docs/todos_self_hosted.md` (`[x] JU-1`), `plan-674.md`, `wave-674.md`, `HANDOFF.md`, verify `AUDIT=PASS` & `REPO_RULES=PASS`, commit and push.
