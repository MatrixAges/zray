# Plan 677 (`JU-4`): `prefer-typed-json-decode` Lint, CLI Static JSON Upgrade & 4-Language Docs Drift Closure

## Phase A: Three Parallel Strictly Disjoint Implementation Tracks & Compiler Enablement

- [x] Track A (`--owns`: `packages/lint/src/semantic/pitfalls/source/{prefer_typed_json_decode,json_decode_keys,json_key_usage,collect}.zx`, `packages/test/tests/semantic_lint/pitfalls_test.ts`): Add `prefer-typed-json-decode` pitfall lint rule split cleanly across `{prefer_typed_json_decode,json_decode_keys,json_key_usage}.zx` (`<= 6` private fns each, zero lint hints, zero callback violations), wire into `collect.zx`, and add 8 positive/negative tests in `pitfalls_test.ts`.
- [x] Bootstrap std enablement (`packages/std/modules.json`) & mixed-project `std:json` intrinsic fix (`packages/compiler/src/{zx/modules/function_import.zig,zx/modules/project/execution/body.zig,rx/analysis/project/mixed/zx.zig}`): Enable `"bootstrap": true` on `"std:float/codec"` and `"std:json"`, deduplicate `FunctionImport.appendJsonMembers` and publish `std:json` intrinsics in `mixed/zx.zig:publishSourceCapabilitiesAndHooks`, build/verify clean monolithic `ReleaseSmall` 3-stage `w677r-stage3` (`w677r-stage1 === w677r-stage2 === w677r-stage3`, `16,017,376 B` / `15.28 MiB`, SHA-256 `4a145e863978db1095d6f161ae99fa30f9a06633ccfbfe6e6a090e7934de7d8f`) + 3× `smoke_stage1.py` (`10.94s/262MB`, `10.86s/262MB`, `10.97s/263MB`) and promote `w677r-stage3`.
- [x] Track B (`--owns`: `packages/cli/src/arguments/commands_info.zx`, `packages/cli/src/cli/profile/{baseline,format_self_profile,static_scan}.zx`, `packages/cli/src/cli/inspect/{list_modules,render,show_report}.zx`): Upgrade static-schema JSON encoding/decoding in `commands_info`, `baseline`, `format_self_profile`, `static_scan`, `list_modules`, and `show_report` to `std:json` (`json.decode` / `json.encode`), removing manual JSON string assembly/escaping while preserving exact JSON schemas and text outputs.
- [x] Track C (`--owns`: `SKILL.md`, `rules/代码规范.md`, `docs/zx_design_doc.md`, `docs/blood_as_teacher.md`, `packages/website/content/docs/{en,zh,ja,ko}/zx_reference.md`, `packages/test/tests/ergonomics/doc_examples_drift_test.ts`): Document typed `std:json` (`decode`, `tryDecode`, `encode`, `encodePretty`) across `SKILL.md`, `rules/代码规范.md`, `docs/`, and 4-language website `zx_reference.md`, document `prefer-typed-json-decode`, and add compiler/lint contract checks in `doc_examples_drift_test.ts`.

## Phase B: Serial Build & Verification

- [x] Rebuild `./zig-out/bin/zxc` (`ReleaseFast`) from promoted `w677r-stage3`.
- [x] Run `pitfalls_test.ts` (`47/47 PASS`), `inspect_profile_test.ts` (`6/6 PASS`), `doc_examples_drift_test.ts` (`5/5 PASS`), `test-standard-json` (`ZXC_RT_SCRUB=1` `PASS`), `packages/compiler` `zig build test` (`PASS`), `--commands-json` (`21` commands matching `zxc --help`), and zero-false-positive `zxc lint` sweep on `packages/test/tests/standard/json/fixtures/*.zx` (`0` `prefer-typed-json-decode` warnings).

## Phase C: Format, Lint, Audits & Closeout

- [x] Format, lint, and verify `<= 360` lines on all 11 touched `.zx` files, pass `AUDIT=PASS` and `REPO_RULES=PASS`, check `[x] JU-4` and `[x] JU-1..4` in `todos_self_hosted.md`, write `wave-677.md`, update `HANDOFF.md`, commit cleanly, and push to `origin/master`.
