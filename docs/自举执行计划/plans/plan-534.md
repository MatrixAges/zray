# Plan 534 — Promote `w534-stage3`, Retire Legacy Zig `std:{float,encoding,integer,string,bytes}`, Close `FS-1`

- **Gate**: `--diagnosis-gate` (`AUDIT=PASS` — 3-stage `stage0` promotion + retiring legacy `.d.zx`/`.zig` files + test bridge migration).
- **Previous `stage0`**: `.zig-cache/verification-tmp/w532-stage3/bin/zxc-bootstrap` (`12.50 MB`).
- **New `stage0`**: `.zig-cache/verification-tmp/w534-stage3/bin/zxc-bootstrap`.

## Checklist

### Phase A: First-Principles `Kind.Vector` Fix + 3-Stage Fixed-Point Pilot & Isolated Smoke (before deleting legacy Zig)

- [x] Diagnose `w534-stage2` ownership-conflict false positives (`append.zx:76`, `walk.zx:32,46`): `packages/genz/src/analysis/uniqueness/return_only_types.zx` lacked `Kind.Vector`, marking all `std:simd` calls non-`return_only` and breaking readonly-borrow analysis in pure-ZX `std:bytes.equals` callers.
- [x] Fix `packages/genz/src/analysis/uniqueness/return_only_types.zx` (`Kind.Vector` -> `pure_value = pure_value[first]`, `nested_collection = false`).
- [x] Diagnose `w534-stage2` Zig compile errors:
    - `execution/part_2_abi.zig` missing `pub const native`: `packages/compiler/src/backends/zig/output/type_shards/scope/scan.zx` only seeded `native`/`layouts` on `"zxc_standard"`, not `"ast_rows"`/`"lowering_host"`.
    - `io/mod_nml4bgyw.zig:12` passing `val_*` by value to `callValue` expecting `*const val_*`: `packages/genz/src/analysis/tasks/parallel/execute/call/build.zx:111` passed `caller_borrow_input: eval.references.borrow_input` without `&& !eval.references.abi_state` (and `packages/genz/src/zx/expressions/requests.zig:70` omitted `and !self.abi_state`).
- [x] Apply fixes in `scan.zx`, `call/build.zx`, and `requests.zig`.
- [x] Build `w534-stage1` (`w532-stage3` -> `w534-stage1`, `ReleaseSmall`, 44s).
- [x] Build `w534-stage2` (`w534-stage1` -> `w534-stage2`, 50s, FIRST build running pure-ZX `std:{float,encoding,integer,string,bytes}` in `zxc-bootstrap`).
- [x] Build `w534-stage3-pilot` (`w534-stage2` -> `w534-stage3-pilot`, 1m29s), verified `stage2 == stage3` SHA-256 `47ffdad818eadfd7fbbcdbbeb972c5d953dc60c8ed84c5d85572ef04fca30b8e`, size `12.61 MB` (`13,222,960 B`), recorded `size -m` sections, deleted `stage1`/`stage2`.
- [x] 15s cooldown + 3-run isolated smoke on `w534-stage3-pilot`: `11.76s/411MB`, `10.63s/410MB`, `10.61s/407MB` (`12.61MB`, all `STAGE1_SMOKE=PASS`).

### Phase B: Retire Legacy `.d.zx` & `.zig` + Migrate Resource Tests (2 disjoint tracks)

- [x] Physically `git rm` `packages/std/interfaces/{float,encoding,integer,string,bytes}.d.zx` and `packages/std/src/{float,encoding,integer,string,bytes}.zig` + `packages/std/src/bytes/{find,reader}.zig` (kept `bytes/fast.zig`).
- [x] **Track 1 (`Build Wiring Cleanup Engineer`)**: removed retired `encoding`/`integer`/`float`/`bytes`/`string`/`zxc_string`/`generated_string` wiring from `std`, `compiler`, `cli`, `pkgs` (8 files).
- [x] **Track 2 (`Std Resource Tests Migration Engineer`)**: removed `zxc_string`/`generated_string`/`src/string.zig` across `packages/test/build/**` & `packages/test/build.zig`, cleaned `path/test_standard.zig`, added pure-ZX bridges `encoding_zx_impl.zig`, `bytes_zx_impl.zig`, `string_zx_impl.zig`, migrated `allocation_test.zig`, `bytes_test.zig`, `string_test.zig`, `native_bytes_test.zig`, and added `Kind.Vector` `return_only` + `abi_state` regression tests in `ownership/returns_test.zig`.
- [x] Kill both subagents immediately upon completion.

### Phase C: Final Bit-Exact `w534-stage3` Promotion & Full Regression

- [x] Fix Zig 0.17.1 Debug `DIBuilder` SEGV when mixing `-fstrip` modules into unstripped `-Odebug` units (`packages/compiler/build.zig:31`).
- [x] Rewrite `packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx` into an iterative SoA worklist (eliminating the 128 KB recursive Debug stack frame overflow on `zlib`/`json`/`compress`).
- [x] Split `encoding-resources` in `packages/test/build.zig` with shared `zxc_standard` (`crypto_zx_impl.createWithStandard`) to avoid `standard_abi.typ_69`/`typ_72` conflict on `simd.loadDeinterleave3/4`.
- [x] Format touched `.zig` / `.zx` files (`node scripts/format.mjs --check` PASS).
- [x] Rebuild final bit-exact `w534-stage2` == `w534-stage3` from post-deletion tree (`SHA-256 8778ce97fa7a2d181d6d2ae739721ed43de66396062ecc7ddc9063355848c8db`, `12.63 MB` / `13,239,440 B`), delete intermediates, 15s cooldown + isolated smoke (Run 1 cold `12.07s/411MB`, Run 2–4 steady-state `10.89s/410MB`, `10.90s/409MB`, `10.88s/408MB`, all `STAGE1_SMOKE=PASS`).
- [x] Full workspace regression with `w534-stage3`: `compiler` (`ReleaseSmall`), `pkgs` (`ReleaseSmall`), `cli` (`ReleaseSafe -j1`), `test-ergonomics` (Debug, default 64 partitions), `test-standard-resources` (`ReleaseSmall -j1`, HTTP 70/70, stdio 50/50, `encoding-resources`, `standard-resources`, `standard-bitset` 4/4), `test-standard-runtime` (`ReleaseSmall -j1`), `test-standard-bytes-scan` (`ReleaseSmall -j1`), `test-ownership-contracts` (`ReleaseSmall -j1`, incl. new `Kind.Vector` & `abi_state` regressions), `test-toolchain test-library-publish` (`ReleaseSmall`), `unref=0` (`manifests=7, all=13360, reachable=13828, exports=11351`), `REPO_RULES=PASS`, `format.mjs --check`.
- [x] Update `.zig-cache/.cleanup-keep` to `w534-stage3`, delete `w532-stage3`, check off **100% of `FS-1` `[x]`** in `todos_self_hosted.md`, write `wave-534.md`, update `HANDOFF.md`, run `--diagnosis-gate` audit, commit & push.

## Disjoint Ownership Table

| Track   | Subagent Role                           | Strictly Owned Paths (`--owns`)                                                                                                                                                                  |
| ------- | --------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Main    | Main Agent                              | `git rm` legacy files, `docs/自举执行计划/**`, `docs/todos_self_hosted.md`, all `zig build`/test/smoke/audit                                                                                     |
| Track 1 | `Build Wiring Cleanup Engineer`         | `packages/std/{src/root.zig,build.zig}`, `packages/compiler/{build.zig,build/parser.zig,build/host_metadata.zig}`, `packages/cli/build/{standard.zig,source.zig}`, `packages/pkgs/build.zig`     |
| Track 2 | `Std Resource Tests Migration Engineer` | `packages/test/{build.zig,build/**}`, `packages/test/tests/standard/resources/{allocation_test,bytes_test,string_test}.zig`, `packages/test/tests/standard/resources/{encoding,bytes,string}/**` |
