# Plan 586 — `BT-7` Pure ZX `Tape` Property Testing, SIMD-vs-Scalar Differential Suites, and FSM `Explore`

- **Target Todo**: `[ ] BT-7` in [docs/todos_self_hosted.md](../../todos_self_hosted.md) (detailed spec in [docs/blood_as_teacher.md](../../blood_as_teacher.md#L187-L194))
- **Gate Mode**: `--wave-gate` (100% pure ZX/RX verification library under `packages/test/src/verify/` + per-module differential suites + `test-verify` build step; zero compiler/language changes, zero prod `.zig` edits, zero `stage0` rebuild)
- **Pinned Stage0**: `.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap` (unchanged)

## Shared Cross-Track Contracts (Pinned Before Dispatch)

### 1. Import Layout

- Core library lives at `packages/test/src/verify/` (`tape/`, `fsm/`, `compare/`, `suites/`, `index.zx`).
- Per-module SIMD-vs-scalar differential suites live at `packages/test/tests/standard/{bytes_scan,json,csv,compress,regex}/diff/` (`main.rx`, `run.zx`, `scalar_ref.zx`, etc.) and import `packages/test/src/verify` via exact relative paths `"../../../../src/verify/tape"`, `"../../../../src/verify/fsm"`, `"../../../../src/verify/compare"` (matching the staged root layout `<out>/src/verify` and `<out>/tests/standard/<mod>/diff`).
- Every compiled `.rx` entry has `<Args in={void} out={SuiteOutput} />` where:
    ```zx
    export type SuiteOutput = {
        suite: string,
        ok: bool,
        cases: u64,
        reach_ok: bool,
        missing_tags: string[],
        mutations_caught: u64,
        mutations_total: u64,
        escaped_mutations: string[],
        replay_token: string,
        failure_detail: string
    }
    ```
- Every suite reads `std:process.argv()` and checks `parseReplayArg(argv)`:
    - Normal mode (no `--replay`): runs boundary cases (`0, 1, 15, 16, 31, 32, 63, 64, 65`) + deterministic seeded `Tape` cases, asserts `ReachTracker.allReached`, runs `breaks` mutation gate (injecting at least 1 real bug per suite, shrinking the failing tape via ShortLex shrinker, and returning the shrunk `bt1_...` token in `replay_token`).
    - Replay mode (`--replay bt1_...` or `--replay=bt1_...`): decodes the `bt1_` token and replays that exact tape!

### 2. Pinned `packages/test/src/verify/` Exports

- **`tape/index.zx`**:
    - Types: `Tape` (`{ bytes: u8[], offset: u64, exhausted: bool }`), `U8Draw` (`{ value: u8, next: Tape }`), `U64Draw` (`{ value: u64, next: Tape }`), `BoolDraw` (`{ value: bool, next: Tape }`), `BytesDraw` (`{ value: u8[], next: Tape }`), `StringDraw` (`{ value: string, next: Tape }`), `ShrinkPhase` (`enum { DeleteChunk, ZeroBytes, BinaryReduce, SwapAdjacent, Done }`), `ShrinkState`, `ShrinkStep` (`{ candidate?: u8[], state: ShrinkState }`).
    - Functions:
        - `fromBytes(u8[]): Tape`
        - `fromSeed({ seed: u64, length: u64 }): Tape`
        - `drawU8(Tape): U8Draw`
        - `drawU64(Tape): U64Draw`
        - `uintRange({ tape: Tape, min: u64, max: u64 }): U64Draw`
        - `drawBool(Tape): BoolDraw`
        - `drawBytes({ tape: Tape, max_len: u64 }): BytesDraw`
        - `drawAscii({ tape: Tape, max_len: u64 }): StringDraw`
        - `drawUtf8({ tape: Tape, max_len: u64 }): StringDraw`
        - `boundaryLength({ index: u64, tape: Tape, max_len: u64 }): U64Draw`
        - `encodeToken(u8[]): string` (`"bt1_<lowercase_base32_no_pad>"`)
        - `decodeToken(string): u8[]?`
        - `parseReplayArg(string[]): string?`
        - `isShortLexSmaller({ a: u8[], b: u8[] }): bool`
        - `initShrink({ failure: u8[], max_steps: u64 }): ShrinkState`
        - `nextCandidate(ShrinkState): ShrinkStep`
        - `reportOutcome({ state: ShrinkState, candidate: u8[], still_fails: bool }): ShrinkState`
- **`fsm/index.zx`**:
    - Types: `ReachTracker`, `ReachSummary` (`{ total: u64, reached: u64, missing: string[] }`), `MutationReport` (`{ ok: bool, total: u64, caught: u64, escaped: string[] }`), `Violation` (`{ state_key: string, trace: string, invariant: string }`), `FrontierItem` (`{ key: string, depth: u64, trace: string }`), `ExploreState`, `PopResult` (`{ current?: FrontierItem, state: ExploreState }`), `ExploreSummary` (`{ ok: bool, explored: u64, unique_states: u64, violation?: Violation }`).
    - Functions:
        - `createReach(string[]): ReachTracker`
        - `hit({ tracker: ReachTracker, tag: string }): ReachTracker`
        - `missing(ReachTracker): string[]`
        - `allReached(ReachTracker): bool`
        - `reachSummary(ReachTracker): ReachSummary`
        - `emptyMutationReport(void): MutationReport`
        - `recordMutation({ report: MutationReport, name: string, failed_as_expected: bool, detail: string }): MutationReport`
        - `initExplore({ initial_key: string, max_states: u64, max_depth: u64 }): ExploreState`
        - `popFrontier(ExploreState): PopResult`
        - `pushTransition({ state: ExploreState, next_key: string, depth: u64, trace: string }): ExploreState`
        - `recordViolation({ state: ExploreState, state_key: string, trace: string, invariant: string }): ExploreState`
        - `exploreSummary(ExploreState): ExploreSummary`
- **`compare/index.zx`**:
    - Types: `SuiteOutput`, `DiffReport` (`{ ok: bool, cases: u64, first_failure?: { tape: u8[], detail: string } }`).
    - Functions:
        - `emptyDiffReport(void): DiffReport`
        - `recordPass(DiffReport): DiffReport`
        - `recordMismatch({ report: DiffReport, tape: u8[], detail: string }): DiffReport`
        - `buildSuiteOutput({ suite: string, diff: DiffReport, reach: ReachTracker, mutations: MutationReport, replay_token: string }): SuiteOutput`
        - `bytesEqual({ a: u8[], b: u8[] }): bool`
        - `u64sEqual({ a: u64[], b: u64[] }): bool`
        - `stringsEqual({ a: string[], b: string[] }): bool`

## Parallel Disjoint Tracks

- [x] **Track 586A — Pure ZX Verification Library & Core/FSM Self-Suites**
    - `--owns`: `packages/test/src/verify`
- [x] **Track 586B — SIMD-vs-Scalar Differential Suites (`bytes_scan`, `json`, `csv`)**
    - `--owns`: `packages/test/tests/standard/bytes_scan/diff`, `packages/test/tests/standard/json/diff`, `packages/test/tests/standard/csv/diff`
- [x] **Track 586C — SIMD-vs-Scalar Differential Suites (`compress`, `regex`)**
    - `--owns`: `packages/test/tests/standard/compress/diff`, `packages/test/tests/standard/regex/diff`
- [x] **Track 586D — Native Runner E2E Harness & `test-verify` Build Wiring**
    - `--owns`: `packages/test/tests/verify`, `packages/test/build/verify.zig`, `packages/test/build.zig`

## Verification Plan (Main Orchestrator Serial)

1. `cd packages/test && zig build test-verify -Dstage0=...` (builds and executes all 7 native compiled pure ZX/RX verification binaries + `--replay bt1_...` roundtrip).
2. Per-file `zxc format --write` and `zxc lint` on all new `.zx`/`.rx` files under `packages/test/src/verify` and `packages/test/tests/standard/*/diff`, `node scripts/format.mjs`, `pnpm run format:check`, `pnpm run test:rules`, `check_repo_rules.py`, and `audit_wave.py --base HEAD --wave-gate --check-serve`.
3. Tick `[x] BT-7` in `docs/todos_self_hosted.md`, write `docs/自举执行计划/waves/wave-586.md`, update `docs/自举执行计划/HANDOFF.md`, commit and push.
