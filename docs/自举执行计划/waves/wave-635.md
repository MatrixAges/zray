# Wave 635 Summary (`AR-31` Fix `mut` Call Scratch-Arena Escape & Drop Safety + Close `DX-65`/`DX-66`)

**Result**: Closed scratch-arena use-after-free and drop-safety holes for `mut`-parameter `Call`s (`placement_observes.zx`, `placement_candidate.zx`, `callee_drop_safe.zx`), completed `DX-65` (`MutProject` growth/guards + `parse_docs.ts` wave parser) and `DX-66` (`test-fs2b` blank-line/spacing fix restoring 9 negative `MemoryOrder` assertions + shared `place_step.zx` helper + port `u8[][]` test), promoted bit-exact `w635-stage3`, and passed all 11 test suites (`PROD_ZIG: +0 -0`).

- **Metrics (3-Stage Fixed Point, Smoke, & Tests)**:
    - Bootstrap: `w635-stage1 == w635-stage2 == w635-stage3` bit-exact (`17,435,616 B` / `16.63 MiB`, SHA-256 `51ead80052e921290c813bebc62d16e31f58d881ad34632923e5119192e57d09`; `./zig-out/bin/zxc` `26,742,656 B`).
    - 3x idle `smoke_stage1.py`: `10.73s / 266MB`, `10.78s / 265MB`, `10.75s / 265MB` (`ast_check=PASS`).
    - Tests: all 11 suites (`test-m2a`, `test-m2b`, `test-fs2b`, `test-simd-semantics`, `test-mut`, `test-bt17` normal & `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`, `test-map-set`, `test-ownership-contracts`, `test-zc-zero-copy`, `test-state`, `test-cz1`) passed with 0 failures.
- **Key Changes**:
    - `uniqueness/order/{placement_model,placement_observes,placement_candidate,callee_drop_safe}.zx` + `build_body_input.zx`: wired `mut_masks`, forced `Use.Escape`, blocked caller scratch reuse, and marked `mut`-param callees non-`drop-safe`.
    - `capability/growth/body.zx`, `mutation/place.zx`, `mut_check/expr/check_return_escape.zx`, `uniqueness/order/{place_step,mut_place,index}.zx`, `state/{element_storage,grown_table}.zx`: closed `DX-65` `MutProject` gaps and unified 3 `mut` chain scanners via `placeStep`.
    - `mut_lowering_test.zig` (+3 tests), `fs2b_system_memory_test.zig` (`DX-66` spacing guard + blank lines), `artifacts/metrics/perf-analysis/scripts/parse_docs.ts` (`DX-65` English wave parser), `todos_self_hosted.md` (`[x] DX-65`, `[x] DX-66`).
- **Verification**: `zxc format --check`, `zxc lint`, `zig fmt --check`, `parse_docs.ts` smoke, `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --diagnosis-gate --unreferenced-bin` (`AUDIT=PASS`) all passed.
