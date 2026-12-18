# Plan 506 (`STD-PA`): Platform-Independent `std:path` and `std:url` Unification

- **Target Todo**: `STD-PA` (`STD-PA-1`, `STD-PA-2`, `STD-PA-3`) in [docs/todos_self_hosted.md](../../todos_self_hosted.md)
- **Design Constraint**: Strictly uphold the platform-independent stdlib rule in `AGENTS.md`: no `std:path/posix` or `std:path/win32` subpaths and no external `Platform` enum/field/parameter in `std:url` (`std:os` remains read-only target query).
- **Acceptance Bar**: Zero remaining `std:path/posix`, `std:path/win32`, `path_posix`, `path_win32`, or `std:url` `Platform` public exports; compiler, `test-standard-runtime`, `test-url-file`, `test-url-api-resources`, `test-standard-resources` (dual-platform internal `path/root.zig` + `standard.path`), `test-url-api-library`, `test-url-api-native`, `w506-stage1 <= 13.00 MB`, `STAGE1_SMOKE=PASS`, `format:zray:check`, `zxc lint`, `test:rules`, `check_repo_rules.py`, and `audit_wave.py --diagnosis-gate --check-serve` all PASS.

## `STD-PA-1`: Remove `std:path/posix` & `std:path/win32` Exports

- [x] Remove `"std:path/posix"` and `"std:path/win32"` registrations from `packages/std/modules.json` and `git rm` `packages/std/interfaces/path/{posix,win32}.d.zx`.
- [x] Remove `path_posix` / `path_win32` exports from `packages/std/src/root.zig` and `packages/compiler/build/standard_types.zig`, keeping unified `std:path` (`Module(builtin.os.tag == .windows, ...)`).
- [x] Update `packages/compiler/src/rx/analysis/project/source_graph/imports/file.zx` to import unified `"std:path"` and update `packages/compiler/README.md` documentation.

## `STD-PA-2`: Remove `Platform` Enum & Fields from `std:url`

- [x] Remove `Platform` enum and `platform` fields from `FilePath` and `FileUrl` in `packages/std/src/url/model.zx` and `packages/std/src/url/index.zx`.
- [x] Update `packages/std/src/url/file/{from_path,to_path,to_bytes}.zx` to resolve target platform automatically via `std:os.platform()` (`== "win32"`) and unified `"std:path"`.

## `STD-PA-3`: Migrate `packages/test/` Suites, Generators & Internal Dual-Platform Zig Tests

- [x] Add optional `platform: ?enum { posix, windows } = null` dispatch to `packages/test/build/{catalog,runtime}.zig` so target-specific runtime suites compile only on their matching target OS.
- [x] Update `packages/test/src/{generate_paths,generate_path_resolution}.ts` to emit unified `"std:path"` imports, regenerate `tests/standard/path/{posix,win32}/*.{zx,jsonl}`, and annotate `suites.json` with `"platform"`.
- [x] Add standalone `test-standard-path` step in `packages/test/build.zig` importing `path_internal` (`packages/std/src/path/root.zig`) without conflicting with `standard` module ownership, and test dual-platform POSIX+Win32 internal algorithms in `packages/test/tests/standard/resources/path_resolve_test.zig`.
- [x] Update `packages/test/src/url_api/{write_suite,file_cases}.ts`, regenerate `tests/standard/url/api/*`, update `suites.json` + `tests/standard/url/api/{library,native}_test.ts` + `tests/standard/resources/url/{zx_url_bridge.zx,zx_impl.zig,file/fixture.zig,file/invalid_test.zig}` + `packages/test/build/url_file.zig`, and verify `library`/`native` (5435/5435 each).
- [x] Fix `ChecksumWriter.rebase` in `packages/std/src/zlib/checksum_writer.zig` to satisfy Zig 0.17.1 `writableSliceGreedyPreserve` (`preserve + capacity` capacity check) so `zlib-gunzip`/`inflate`/`inflate_raw` pass cleanly in `test-standard-runtime`.

## Verification & Closeout

- [x] Format/lint modified `.zx` files, rebuild `packages/cli` (`ReleaseSafe`), confirm zero stray references, and pass all targeted compiler/test/Stage1/smoke/repo-rule checks.
- [x] Update `docs/todos_self_hosted.md` (`[x] STD-PA`, `[x] STD-PA-1..3`), `plan-506.md`, `wave-506.md`, `HANDOFF.md`, commit cleanly, and push to `origin/master`.
