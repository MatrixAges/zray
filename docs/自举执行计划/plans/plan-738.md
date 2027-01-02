# Wave 738 Plan — Close `DX-50` (`std:bytes` in-place LE writers + `memo/disk/write/` collapse & `mut` rewrite + `SKILL.md`) and `[x] DX-43`

## Preconditions

- Pinned `stage0`: `.zig-cache/verification-tmp/w736-stage3/bin/zxc-bootstrap` (`17,051,648 B`, SHA-256 `130fd2aed6dc52bd58ba396b58347aeeaecb04f189bb1ce102a462d7c67d21c8`).
- Clean worktree on `master`; 0 worktrees; strictly `Workspace="inherit"`, `Model="Gemini Hydrogen (High)"`.
- Zero production `.zig` changes (`PROD_ZIG = +0/-0`); never touch `packages/website/`; subagents must NOT run `zig build`, `zxc build`, `zxc-bootstrap`, or global `zxc format --write`.

## Concurrent Implementation Tracks (Disjoint `--owns`)

### Track A — `std:bytes` in-place LE writers & `SKILL.md`

- `--owns`: `packages/std/src/bytes/write_le.zx`, `packages/std/src/bytes/index.zx`, `SKILL.md`
- [x] Create `packages/std/src/bytes/write_le.zx` exporting `writeBytes`, `writeU16Le`, `writeU32Le`, `writeU32sLe`, `writeU64Le`, `writeU64sLe` with `mut buf: u8[]`, overflow-safe `error.IndexOutOfBounds` checks, and zero heap allocations.
- [x] Re-export all 6 functions alphabetically in `packages/std/src/bytes/index.zx`.
- [x] Add a concise zero-allocation `mut` + `std:bytes` buffer-writing example and guidance in `SKILL.md` (explicitly banning fake single-iteration `loop(cursor, ...)`).

### Track B — `memo/disk/write/` collapse & `mut` rewrite

- `--owns`: `packages/genz/src/analysis/uniqueness/memo/disk/write/`
- [x] Define `Cursor` in `model.zx`; rewrite `cursor.zx` with `mut cursor: Cursor` performing direct in-place `cursor.buf[pos + k]` writes (zero fake single-iteration `loop(cursor, ...)` workarounds, and avoiding `stage0` `bundle_bootstrap.z` circularity on newly added `std:bytes` exports).
- [x] Merge `sizes/<name>.zx` + `records/<name>.zx` into `settled.zx`, `demanded.zx`, `planned.zx`, `flowed.zx` (`measureRange` + `mut cursor` `writeRange`); update `encode.zx`; delete `primitives/` (9 files), `digest.zx`, `sizes/` (4 files), and `records/` (4 files).

### Track C — `std:bytes` in-place tests & allocation assertions

- `--owns`: `packages/test/tests/standard/resources/bytes/zx_bytes_bridge.zx`, `packages/test/tests/standard/resources/bytes/zx_impl.zig`, `packages/test/tests/standard/resources/bytes_test.zig`
- [x] Extend `zx_bytes_bridge.zx` (ops 15..21) and `zx_impl.zig` wrappers for `writeU16Le`/`writeU32Le`/`writeU64Le`/`writeU32sLe`/`writeU64sLe`/`writeBytes` and loop batch invariance.
- [x] Add round-trip, `error.IndexOutOfBounds` overflow/bounds, and counting-allocator zero-allocation tests in `bytes_test.zig`.

## Serial Verification & Closure (Main Agent Only)

- [x] Kill all subagents; run Batch 1 (`packages/compiler` test + root `zig build` + `packages/cli` test) and Batch 2 (`test-standard-core-resources`, `test-doc-examples`, `test-mut`, `test-semantic-lint`).
- [x] Rebuild monolithic `stage1` (`ReleaseSmall -Dgenerated-partitions=0 -Dstage0=.../w736-stage3/bin/zxc-bootstrap`), run `smoke_stage1.py --profile release-small-mono` and `--report-unreferenced --workspace`, and confirm zero fake `loop(cursor, ...)` remains in `memo/disk/write/`.
- [x] Check off `[x] DX-50` and `[x] DX-43` in `docs/todos_self_hosted.md`, update `plan-738.md`, write `wave-738.md`, update `HANDOFF.md`, pass `check_repo_rules.py` & `audit_wave.py --wave-gate`, commit (`feat(...)`), and push `origin/master`.
