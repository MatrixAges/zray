# Plan 585 — `BT-6` Official Deterministic In-Memory Test Doubles `std:test/*` & Stateful `<Provider>`

- **Target Todo**: `[ ] BT-6` in [docs/todos_self_hosted.md](../../todos_self_hosted.md) (detailed spec in [docs/blood_as_teacher.md](../../blood_as_teacher.md#L179-L185))
- **Gate Mode**: `--wave-gate` (pure ZX `std:test/*` + compiler `<Provider>` stateful monomorphization; zero syntax changes, zero new `stage0`, thin Zig host glue `<= 50` lines per file)
- **Pinned Stage0**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (unchanged; `std:test/*` is NOT `bootstrap: true`, so bootstrap compiler binary size does not grow)

## Shared Cross-Track Contracts (Pinned Before Dispatch)

### 1. Public `std:test/*` Module Specifiers (`packages/std/modules.json`)

- `std:test/fs` -> `src/test_doubles/fs/index.zx` (replaces `Fs` / `capability="fs"`)
- `std:test/clock` -> `src/test_doubles/clock/index.zx` (replaces `Clock` / `capability="clock"` or `"time"`)
- `std:test/random` -> `src/test_doubles/random/index.zx` (replaces `Random` / `capability="random"`)
- `std:test/http` -> `src/test_doubles/http/index.zx` (replaces `Http` / `capability="http"`)
- `std:test/log` -> `src/test_doubles/log/index.zx` (replaces `Logger` / `capability="logger"` or `"log"`)

### 2. Pinned Helper Exports (Used by Tests in Track 585D)

- `std:test/fs`: all 25 `Fs` capability methods matching exact `std:fs` types (`readFile`, `readFilePrefix`, `readFileOptional`, `readText`, `writeFile`, `writeFileAtomic`, `writeText`, `truncate`, `readRange`, `chmod`, `mkdir`, `readdir`, `readdirMetadata`, `readdirMetadataBytes`, `mkdtemp`, `rmdir`, `stat`, `statBytes`, `lstat`, `unlink`, `unlinkIfExists`, `rename`, `copyFile`, `realpath`, `readlink`) + `reset(void): void`, `seedFile({ path: string, data: u8[] }): void`, `seedText({ path: string, content: string }): void`, `hasFile(string): bool`, `snapshotText(string): string?`.
- `std:test/clock`: `monotonicNs(void): u64`, `nowUnixNs(void): i64` (exact match to `std:time/now_unix_ns.zx`), `sleepMs(u64): void` + `reset(void): void`, `setMonotonicNs(u64): void`, `setUnixNs(i64): void`, `advanceNs(u64): void`, `advanceMs(u64): void`, `sleepCount(void): u64`.
- `std:test/random`: `randomBytes(u64): u8[]`, `randomUuidV4(void): string` (pure ZX Xoshiro256++ + SplitMix64 seed) + `setSeed(u64): void`, `reset(void): void`.
- `std:test/http`: `request(Options): Response` (exact `std:http` nominal types) + `registerRoute({ method?: Method, url: string, prefix?: bool, status: u16, headers: Header[], body: u8[] }): void`, `registerTextRoute({ method?: Method, url: string, status: u16, body: string }): void`, `recordedRequests(void): RecordedRequest[]` (`{ url: string, method: Method, headers: Header[], body?: u8[] }`), `reset(void): void`.
- `std:test/log`: `debug(string): void`, `info(string): void`, `warn(string): void`, `error(string): void` + `entries(void): LogEntry[]` (`{ level: string, message: string }`), `count(void): u64`, `reset(void): void`.

### 3. Compiler Stateful `<Provider>` Semantics

- `.rx` references to `std:*` (such as `<Provider capability="fs" with="std:test/fs" />` or `<Call fn="std:test/fs.seedText" />`) are discovered by `standard_sources.augment` even when no `.zx` imports them.
- `validate_cap_provider.zx` allows stateful capability provider methods (`useState` / `*.state.zx`) and normalizes capability aliases (`"log"` -> `"logger"`, `"time"` -> `"clock"`).
- `cap_rewrite` clones callers in post-order, merges inherited `stores` from remapped callees, rewrites remapped `Call` (and `Parallel`) IR expressions (`extra`/`lhs`/`rhs`) to pass store slot indices, and switches `orig.stores.paths.len == 0` callers to `StoreMode.orchestration` so `validateIr` and `genz` lower cleanly without stale transaction snapshots.
- `rx/analysis/project/mixed/zx.zig` structurally authorizes store paths introduced by any `<Provider capability=... with=... />` module (zero path-prefix whitelist), working identically for `std:test/*` and arbitrary user-defined stateful providers.
- `rx/analysis/context/capability_descriptors.zx` centralizes canonical capability names and aliases shared by `validate_cap_provider.zx` and `firewall/map_capability.zx`.

## Parallel Disjoint Tracks

- [x] **Track 585A — Compiler Stateful `<Provider>` & RX `std:*` Discovery**
    - `--owns`: `packages/compiler/src`
- [x] **Track 585B — Pure ZX + `*.state.zx` In-Memory `std:test/fs`**
    - `--owns`: `packages/std/src/test_doubles/fs`
- [x] **Track 585C — `modules.json` + Pure ZX `std:test/{clock,random,http,log}`**
    - `--owns`: `packages/std/modules.json`, `packages/std/src/test_doubles/clock`, `packages/std/src/test_doubles/random`, `packages/std/src/test_doubles/http`, `packages/std/src/test_doubles/log`
- [x] **Track 585D — Stateful `<Provider>` & `std:test/*` E2E Test Suite**
    - `--owns`: `packages/test/tests/state`, `packages/test/tests/standard/test_doubles`, `packages/test/build/test_doubles.zig`, `packages/test/build.zig`

## Verification Plan (Main Orchestrator Serial)

1. `cd packages/compiler && zig build test -Dstage0=...`
2. `cd packages/cli && zig build && zig build test -Dstage0=...`
3. `cd packages/test && zig build test-m4 test-state-capability-provider test-standard-test-doubles -Dstage0=...` (exact step names verified in `packages/test/build.zig`)
4. Per-file `zxc format --write` / `zxc lint`, `pnpm run format:check`, `pnpm run test:rules`, `check_repo_rules.py`, `audit_wave.py --base HEAD --wave-gate --check-serve`.
5. Tick `[x] BT-6` in `docs/todos_self_hosted.md`, write `docs/自举执行计划/waves/wave-585.md`, update `docs/自举执行计划/HANDOFF.md`, commit and push.
