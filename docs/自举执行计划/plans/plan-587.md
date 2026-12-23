# Plan 587 — `BT-8` Cross-Platform `IoKind`, Raw Byte Paths (`std:fs`/`std:process`/`std:cli`), Anti-HashDoS `std:secure_map`, and Gateway Hardening

- **Target Todo**: `[ ] BT-8` in [docs/todos_self_hosted.md](../../todos_self_hosted.md) (detailed spec in [docs/blood_as_teacher.md](../../blood_as_teacher.md#L195-L202))
- **Gate Mode**: `--wave-gate` (thin `sys/*`, `gateway/*` & `cap_rewrite.zig` Zig updates `<= 50` net lines per file + pure ZX `std:io_error`, `std:fs` raw-byte methods, `std:process.argvBytes`, `std:cli.parseBytes`, `std:hash.siphash13`, `std:secure_map`, and pure ZX `<Provider>` `Capture`/`Task` error-set widening; zero `stage0` rebuild)
- **Pinned Stage0**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (unchanged)

## Shared Cross-Track Contracts (Pinned Before Dispatch)

### 1. Platform-Agnostic `IoKind` (`packages/std/src/io_error/`, registered as `std:io_error` with `"bootstrap": true`)

- Exported from `std:io_error` AND re-exported by `std:fs`, `std:http`, and `std:process`:
    ```zx
    export enum IoKind {
        NotFound,
        PermissionDenied,
        BrokenPipe,
        WouldBlock,
        AlreadyExists,
        InvalidInput,
        TimedOut,
        IsDirectory,
        NotEmpty,
        Unexpected
    }
    ```
- Exported function `classifyError(err_name: string): IoKind` (re-exported by `std:fs`, `std:http`, `std:process`), mapping OS/runtime error names cleanly into the 10 platform-agnostic `IoKind` variants (zero OS branching in user code).
- `sys/process.zig` stops folding `error.BrokenPipe` into `InputOutput` (preserves `BrokenPipe` in `ExecStatusError`/`ExecStdoutError`), and `sys/http.zig` preserves `BrokenPipe` and `WouldBlock` instead of collapsing them to `Unexpected`.

### 2. Raw `u8[]` Byte Paths & Argv Chain (`std:fs`, `std:test/fs`, `std:process`, `std:cli`)

- `std:sys/io` + `std:fs` (`export capability Fs`) + `std:test/fs` add 4 raw-byte path methods (using `path_util.validateBytes`, rejecting NUL only, lossless on non-UTF-8 POSIX paths):
    - `readFileBytes({ path: u8[], max_bytes: u64 }): u8[]`
    - `writeFileBytes({ path: u8[], data: u8[] }): void`
    - `renameBytes({ from: u8[], to: u8[] }): void`
    - `unlinkBytes(u8[]): void`
- `std:sys/process` + `std:process` (`export capability Process`) adds:
    - `argvBytes(void): u8[][]` (returns raw OS argv bytes without UTF-8 rejection!)
- `std:cli` adds raw-byte argument extraction (`packages/std/src/cli/parse/parse_bytes.zx`, exported as `parseBytes` + `RawCliArgs` type in `std:cli`):
    - `parseBytes({ argv: u8[][], value_flags: string[] }): RawCliArgs` where `RawCliArgs = { flags: Map<string, u8[]>, positionals: u8[][] }` (splits `--flag=val`, `--flag val`, `--` terminator, and raw `u8[]` positional path arguments losslessly so raw non-UTF-8 filenames pass straight from `process.argvBytes()` into `fs.readFileBytes`/`writeFileBytes`/`renameBytes`/`unlinkBytes`!).

### 3. Pure ZX SipHash-1-3 (`std:hash`) & Anti-HashDoS `std:secure_map`

- `std:hash` (`packages/std/src/hash/siphash13.zx`, exported in `packages/std/src/hash/index.zx`):
    - `export type SipKey = { k0: u64, k1: u64 }`
    - `export function siphash13({ key: SipKey, data: u8[] }): u64`
    - `export function siphash13Text({ key: SipKey, text: string }): u64`
- `std:secure_map` (registered in `packages/std/modules.json` with `"bootstrap": false`, `root: "src/secure_map"`, `entry: "src/secure_map/index.zx"`):
    - `export type Entry = { key: string, value: string }`
    - `export type BytesEntry = { key: u8[], value: u8[] }`
    - `export type SecureMap = { k0: u64, k1: u64, occupied: bool[], hashes: u64[], keys: string[], values: string[], count: u64 }`
    - Functions:
        - `create(void): SecureMap` (draws 16 random bytes from `std:random.randomBytes(16)` for 128-bit secret SipHash-1-3 key!)
        - `createWithKey(SipKey): SecureMap` (pure deterministic constructor for tests)
        - `hashKey({ map: SecureMap, key: string }): u64`
        - `size(SecureMap): u64`
        - `has({ map: SecureMap, key: string }): bool`
        - `get({ map: SecureMap, key: string }): string?`
        - `set({ map: SecureMap, key: string, value: string }): SecureMap` (open-addressed power-of-2 `& mask`, load factor `<= 70%`)
        - `delete({ map: SecureMap, key: string }): SecureMap` (true O(1) backward-shift deletion, zero tombstones)
        - `keys(SecureMap): string[]`
        - `entries(SecureMap): Entry[]`

### 4. Gateway HTTP/WebSocket Header & Chunked Trailer Hardening (`packages/std/src/gateway/`)

- `http1_parse.zig`:
    - `pub const max_header_count: usize = 128;` (exceeding returns `error.HeaderTooLarge` -> HTTP 431).
    - Validate request `target` (reject control bytes `< 0x20`, `0x7f`, or embedded whitespace -> `error.BadRequest`).
    - Reject duplicate `Host` headers and duplicate `Transfer-Encoding` headers (-> `error.BadRequest`).
    - Bound `ChunkedDecoder` total trailer bytes (`max_trailer_bytes: usize = 8192`) so chunked trailers cannot cause unbounded DoS (-> `error.InvalidChunk` / `error.PayloadTooLarge`).
- `ws_codec.zig`:
    - Enforce `max_header_count` (`128`), `isTchar` on header names, reject control chars in header values & target, and reject duplicate `Host` headers.
- Document built-in `Map`/`Set` (fast non-cryptographic `Wyhash`) vs `std:secure_map` (SipHash-1-3 anti-HashDoS) security boundary in `docs/zx_design_doc.md`.

## Parallel Disjoint Tracks

- [x] **Track 587A — `sys/*` Raw Byte Paths, `argvBytes`, `IoKind`, `std:cli.parseBytes` & `std:test/fs` Parity**
    - `--owns`: `packages/std/modules.json`, `packages/std/src/sys`, `packages/std/interfaces/sys`, `packages/std/src/io_error`, `packages/std/src/fs_std`, `packages/std/src/http_std`, `packages/std/src/process_std`, `packages/std/src/cli`, `packages/std/src/test_doubles/fs`
- [x] **Track 587B — Pure ZX SipHash-1-3 (`std:hash`) & Anti-HashDoS `std:secure_map`**
    - `--owns`: `packages/std/src/hash`, `packages/std/src/secure_map`
- [x] **Track 587C — Gateway Header/Trailer Hardening & Map Security Boundary Doc**
    - `--owns`: `packages/std/src/gateway`, `docs/zx_design_doc.md`
- [x] **Track 587D — `BT-8` Gateway Unit Tests & Native E2E Security/IoKind/BytePath Suite**
    - `--owns`: `packages/test/tests/standard/gateway/reactor_test.zig`, `packages/test/tests/standard/bt8_security`, `packages/test/build/bt8_security.zig`, `packages/test/build.zig`
- [x] **Track 587E — Compiler `<Provider>` `Capture`/`Task` Error-Set Widening**
    - Discovery from Track 587D verification: when `<Provider capability="fs" with="std:test/fs" />` clones a function containing `try fs.statBytes(...)` (`ExpressionKind.Capture`), the pure ZX provider (`std:test/fs`) infers ZX runtime errors (`IndexOutOfBounds`, `Overflow`, `InvalidUtf8Boundary`, `OutOfMemory`) that are not in the native `SysIo.statBytes` `throws` set, causing `validateIr` (`effects/body.zx`) and Zig `@as(Layout, .{ err, null })` coercion to fail.
    - Fix from first principles: keep subset validation in `packages/compiler/src/zx/ir/canonical/validation/effects/body.zx` (`members ⊆ allowed`), and add a pure ZX pass `widen_cap_captures.zx` in `packages/compiler/src/rx/analysis/context/` (called from `plan_cap_rewrite.zx` after `build_cap_clones.zx`) that analyzes `Capture`/`Task` operands in cloned functions and, whenever `actual_members ⊈ old_error_set`, appends deduplicated widened types (`ErrorSet` + enclosing `Optional`/`Tuple`/`Task`/container types) into an `added_types` delta, remaps `expr_types`, `symbol_types`, and `ErrorValue` `lhs` indices cleanly, and rejects unsafe escape/non-default exhaustive-switch violations with a clear `capability` diagnostic; wire `added_types` (`appendDelta` + `noteTypesAppended`), `expr_types`, and `symbol_types` thinly in `packages/compiler/src/rx/analysis/project/mixed/cap_rewrite.zig`.
    - `--owns`: `packages/compiler/src/rx/analysis/context`, `packages/compiler/src/rx/analysis/project/mixed/cap_rewrite.zig`
- [x] **Track 587F — Clear Capture Boundary Inside `genz` StoreContext Adapter Methods**
    - Discovery from Track 587E E2E verification (`validateIr` passed, Zig compilation failed on `label not found: 'zx_capture_31'` inside `StoreContext_32`): when lowering `try stateful_call()` (`ExpressionKind.Capture`), enclosing `bases.capture` leaked into `packages/genz/src/analysis/store/adapter/initialize.zx`, causing fallible adapter methods (`commit`/`begin`/`commitTransaction`/`commitPrepared`/`readRefSlot` `!void`) inside the inner Zig `struct` to emit `catch |zx_error_N| break :zx_capture_M ...` across a Zig `fn` boundary instead of plain `try`.
    - Fix: clear `capture: null` on `bases` in `packages/genz/src/analysis/store/adapter/initialize.zx` (matching `packages/genz/src/analysis/allocator/emit.rx:12`).
    - `--owns`: `packages/genz/src/analysis/store/adapter/initialize.zx`

## Verification Plan (Main Orchestrator Serial)

1. `cd packages/compiler && zig build test -Dstage0=...`
2. `cd packages/cli && zig build -Dstage0=... && zig build test -Dstage0=...`
3. `cd packages/test && zig build test-gateway-reactor test-gateway test-standard-test-doubles test-standard-bt8-security -Dstage0=...`
4. Per-file `zxc format --write` / `zxc lint`, `node scripts/format.mjs`, `pnpm run format:check`, `pnpm run test:rules`, `check_repo_rules.py`, `audit_wave.py --base HEAD --wave-gate --check-serve`.
5. Tick `[x] BT-8` in `docs/todos_self_hosted.md`, write `docs/自举执行计划/waves/wave-587.md`, update `docs/自举执行计划/HANDOFF.md`, commit and push.
