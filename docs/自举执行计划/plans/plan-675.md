# Plan 675 (`JU-3`): 3-Stage Fixed-Point Promotion, Zero-Copy / `UmbraStr` / Stack-Concat Tests & Isolated GH Archive / `BT-14` Benchmarks

## Phase A: Monolithic `ReleaseSmall` 3-Stage Fixed-Point & `stage0` Promotion

- [x] Run clean monolithic `ReleaseSmall` 3-stage self-compilation (`stage0=w671-stage3` -> `w675-stage1` -> `w675-stage2` -> `w675-stage3`) and confirm `w675-stage2` === `w675-stage3` byte-for-byte SHA-256.
- [x] Run 3x idle `smoke_stage1.py` against `w675-stage3` (`STAGE1_SMOKE=PASS`, `ast_check=PASS`, `wall <= 12s`, RSS curve pass).
- [x] Promote `w675-stage3` in `.zig-cache/.cleanup-keep` (retiring `w671-stage3` & `w675-stage{1,2}`), and rebuild `ReleaseFast` `./zig-out/bin/zxc`.

## Phase B: 3 Parallel Strictly Disjoint `--owns` Test & Benchmark Tracks

- [x] Track A (`--owns`: `packages/test/tests/standard/json/{typed_pilot_test.zig,fixtures/typed_pilot.zx,fixtures/typed_pilot_models.zx}`): Add 64-event GH Archive `Event[]` zero-copy `CountingAllocator` verification (>23B UUIDs/URLs/event types + nested `"actor"`/`"repo"`/`"payload"` unknown skips -> 0 per-string heap allocs, all pointers in input slice), exact depth-128 vs 129 boundary, and Layer-1->Layer-2 transition duplicate-field check.
- [x] Track B (`--owns`: `packages/test/tests/collections/ju2_template_umbra_test.zig`, `packages/test/tests/collections/fixtures/`): Add adversarial template stack-buffer escape boundaries (in-loop borrowed `<= 128B` zero-alloc vs cross-iteration `loop` retention vs `Map.set` short/long keys), `UmbraStr` `0B`/`1..4B`/`5..12B`/`13B+` edges + 4B prefix collision short-circuit, and high-churn `<State>` `promoteEpoch` under `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`.
- [ ] Track C (`--owns`: `skills/blood-as-teacher/subsystems/`, `skills/blood-as-teacher/scripts/run_subsystems.py`): Switch `json_ndjson_bench.zx` `parseLineStream` to typed `json.tryDecode` (`Rec`, preserving checksum `1914450096090144537`), and add deterministic 16,384-event GH Archive `Event[]` typed `json.decode` side-by-side Blood vs zray benchmark `json_gharchive_events` with bit-exact checksum parity.

## Phase C: Serial Tests, Idle Isolated Benchmarks & Closeout

- [ ] Run `test-standard-json` (`ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`), `test-ju2` (`ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`), and `test-ownership-contracts` serially against promoted `w675-stage3` + `./zig-out/bin/zxc`.
- [ ] Run idle isolated `BT-14 --assert-target` (7/7 `<= 1.06x` Blood, RSS `<= 1.50x`) and `wasm_kernels` (`json_ndjson_64k` & `json_gharchive_events` `<= 1.06x` Blood, exact checksum match).
- [ ] Check `[x]` in `todos_self_hosted.md` (`JU-3` and `BT-14`), update `wave-675.md` and `HANDOFF.md`, pass `AUDIT=PASS` & `REPO_RULES=PASS`, commit and push.
