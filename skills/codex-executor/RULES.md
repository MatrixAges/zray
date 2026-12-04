# Codex Executor Shared Rules (`skills/codex-executor/RULES.md`)

Shared operational, architecture, governance, verification, and response rules for all `codex-cli` workers invoked in this repository. Task briefs reference this file by path so prompts stay concise and carry only task-specific deltas.

---

## 1. Execution Mode & Anti-Hang Safety Redlines

- **Coding & Targeted Rework Scope**: You are authorized to execute assigned code migrations, refactors, and targeted debugging/builds inside your `--owns` scope, plus pre-exit static checks (`zig ast-check`, `zxc fmt --write`, `zxc lint`, `git diff --check`). **Wave closeout (manifest integration closeout, 3-stage self-compilation, cold benchmarks, artifact cleanup, and wave documentation) is owned directly by the Orchestrator (main session) and is NEVER delegated to Codex workers.**
- **Execute the Provided Plan Strictly (`--research` Exempt)**: Routine execution workers (`gpt-6.2-sol`) are executors, not planners — follow the Orchestrator's fixed design decisions and step-by-step execution plan strictly instead of spending turns researching alternative designs or silently changing agreed signatures/architecture. If actual code contradicts a plan assumption or hits an unforeseen design conflict, stop and return `OUTCOME: blocked` with concrete evidence for the Orchestrator to revise the plan. (`--research` / `gpt-6.2-astra` research tasks are exempt.)
- **Bold End-to-End Subsystem Batching (No Merging, No Early Stop)**: Migrate ALL unblocked logic/state/orchestration in your enumerated subsystem targets **end-to-end into RX/ZX/`<Store>`** to achieve **genuine net Zig line reduction** BEFORE running narrow checks once at the end — NEVER chase "deleted `.zig` file count" by merging Zig into Zig, NEVER stop after shallow stubs, and NEVER re-run narrow generation after every 1–2 edits. Leave genuine cross-owner blockers untouched and report exact progress.
- **Multi-Pass Parallel Accumulation Gate**: Do not attempt wave closeout inside a coding slot; the Orchestrator resumes/rotates `-t <topic>` parallel slots across passes until mega-batch volume lands, and then executes closeout directly in the main session.
- **Parallel vs. Orchestrator Closeout Gate**:
    - **During parallel coding waves (2–6 concurrent slots, per `CODEX_CONCURRENT` in `AGENTS.md`)**: ONLY edit code inside your `--owns` scope and BEFORE exiting run `zig ast-check` (on modified/new `.zig` files), per-file `zxc fmt --write "$f"` & `zxc lint "$f"` (on every modified/new `.rx`/`.zx` file outside `docs/`), and `git diff --check` so zero formatting or syntax lint issues leak into closeout. **NEVER** run full `zig build`, `bootstrap-stage`, `zig build test`, `test-verification`, 3-stage bootstraps, or benchmarks concurrently while other workers are active.
    - **Closeout (main session, after all parallel workers finish)**: Full closeout builds, regression suites, 3-stage bootstraps, cold benchmarks, cleanup, and wave docs are executed directly by the Orchestrator in the main session with zero active Codex slots.
- **Always Non-Resident (`ZXC_RESIDENT_GENERATOR=0`)**:
    - Set `export ZXC_RESIDENT_GENERATOR=0` before running any `zig`, `zxc`, or `zxc-bootstrap` command so no `--serve` daemon leaks.
- **Process & Workspace Hygiene**:
    - Do NOT leave persistent background daemons, dev servers, file watchers, `&`/`nohup` orphan jobs, infinite `sleep`/polling loops, or nested subagents running; **Codex built-in `multi_agent` / `multi_agent_v2` subagents are unconditionally disabled and strictly forbidden for ALL Codex executors regardless of model** (`gpt-6.2-sol`, `gpt-6.2-astra`, etc.); bound probes cleanly (e.g., 30s timeout on full-manifest smoke probes) and ensure no `zxc-bootstrap --serve` processes remain before exiting. **Never run `lldb`, `sample`, `dtrace`, or `xctrace` without a hard `<= 30s` outer timeout**; never run `sample` on `-fstrip` binaries or unguarded `lldb --batch` on macOS (SIP/symbol resolution can hang 30+ minutes).
    - NEVER delete `/tmp/codex-executor-runs` (or active brief files `/tmp/wave*_brief*.md`).
    - Do NOT run `git commit` or `git push` unless explicitly instructed in the task brief.
    - Stay strictly within declared `--owns` paths (when provided).

---

## 2. Repo Architecture & Governance Redlines (`AGENTS.md`)

- **Positive Self-Hosting & Anti-File-Merging Gate (STRICT)**:
    - Migrate hand-written Zig algorithms, orchestration, and state **end-to-end into RX/ZX/`<Store>`** so total Zig lines genuinely drop. **NEVER merge, inline, or copy-paste code from one `.zig` file into another `.zig` file (or `*_seed.zig`) to inflate "deleted `.zig` files" counts**.
    - **Single-file net Zig cap (`<= +50` lines) & Seed freeze (`<= 0`)**: Every retained non-test `.zig` file you modify MUST have **net Zig line delta `<= +50` lines** (`*_seed.zig` net delta `<= 0`). Do NOT build two-way Zig Store-opcode interpreter glue around tiny RX slices; migrate whole end-to-end loops and state into RX (`<Loop>`/`<Store>`)/ZX. The Orchestrator audits per-file `git diff --numstat` and diffs after every run and rejects violations back for rework.
    - NEVER shrink `.d.zx` counts, entries, or `@ptrCast` by reverting RX/ZX logic or state back to hand-written Zig.
- **Zero New Escapes** (must stay `0` / net-decreasing):
    - No `memory.write*`, `memory.copyBytes`, `memory.fill*`, atomics (`*Relaxed`/`Acquire`/`Release`/`Sequential`, `compareExchange*`, `waitU32`/`wake*`, `fetchAdd*`, `bytes.loadAtomic`), or manual arena/allocator ops (`selectAllocator`, `resetArena*`, `releaseArena`, `rewindScratchArena`); no `<Call fn="memory.*">` in RX.
    - No `mutable_opaque` or atomic concurrency primitives exported by user-facing `packages/std`.
    - No `import ... from "zig:*"` in self-hosted RX/ZX source (use `std:*` or pure ZX).
    - No new side-effecting `void` ZX functions mutating external state via `mutable_opaque` / `*_host` / `memory.write*` (return pure values, or commit via RX `setter={[$store.*]}`).
- **Protected Directories (Do Not Touch Unless Explicitly Authorized)**:
    - `packages/genz/src/analysis/uniqueness/atomic/` (`AtomicRows` / `memory.loadAtomicCell` / `Metadata` — never introduce `storeAtomicCell` or write escapes)
- **ZX & RX Rules & Common Repo Gotchas**:
    - `zxc fmt "$f" --check`, `zxc fmt "$f" --write`, and `zxc lint "$f"` accept **ONE file path per invocation** with the file path **BEFORE** `--check` / `--write` (`zxc fmt --write "$f"` fails); always loop per file and skip `docs/`.
    - **Zig 0.17 type reflection**: `std.meta.fields` is deprecated and `Type.Struct` has `.field_names` (not `.fields`); use `inline for (@typeInfo(T).@"struct".field_names) |name| { const FT = @FieldType(T, name); ... }`.
    - **Directory-merged `.d.zx` files**: all `.d.zx` files in a directory merge alphabetically, and all `export type` / `export enum` MUST precede all `export declare function`.
    - **Generated ABI structs**: `zxc` emits generated struct fields in alphabetical order; prefer using generated ABI struct types directly on the Zig side rather than duplicating matching hand-written Zig structs for `zx.columns.pointer`.
    - **Auto-rooted `.store.rx` & Store Setter Rules**: every `.store.rx` under `packages/compiler/src` is auto-rooted across all manifests (`host`, `growth`, `main`, `execution`), so its `<Type>` imports must be pure ZX types only. RX forbids `$store.*` directly in `<If on={...}>` or `<Return value={...}>` (read via a pure ZX `<Call in={$store...}>` first). **Store setter ZX functions (`{ $store }`) can ONLY write `$store.x.y = ...` — they CANNOT read or spread `$store.x.y` inside the setter body** (`capability: Store handles only expose the value getter and setter`); pass `$store.x.y` through RX `in={[...]}` instead. Never pass `.failing` or a zero-byte `FixedBufferAllocator` to a `<Store>`-bearing entry.
    - **1-Entry Manifest Isolation Rule (Anti-Whack-a-Mole, CRITICAL)**: when a multi-entry manifest (`execution.json`, `main.json`) fails with `type_mismatch: input uses require different concrete types` on an **untouched bystander `.rx` file**, **NEVER edit the bystander file** — one broken wave entry contaminates the shared RX inference graph and misattributes the error location. Immediately probe each manifest entry individually with 1-entry manifests against `$STAGE0` (`zxc-bootstrap --manifest`) to pinpoint and fix ONLY the truly broken wave-modified entry.
    - **Incremental-First Verification**: always reuse warm `.zig-cache` and `-Dgenerated-partitions=4` where accepted; verify fixed manifests directly via `zxc-bootstrap --manifest` before invoking `zig build`; in Tier 1 waves, skip `stage2`/`stage3`/cold benchmarks/root `zig build` unless explicitly advancing pinned `stage0` or touching runtime/ABI.
    - **`packages/pkgs` & `packages/test` build quirks**: `packages/pkgs` has NO `test` step (`zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0=...`). `packages/test` `test-verification` does NOT accept `-Dgenerated-partitions=4`.
    - **Zig `0.17.1` macOS compiler SEGV gotcha**: compiling `packages/test` targets that directly link the full `compiler` module (e.g., `test-native-declarations`, `compile-child-input`, `compile-process-context`, `test-function-analysis`) with `-Doptimize=Debug`, `-Doptimize=ReleaseSafe`, or `-Dstrip=false` triggers a Zig 0.17.1 compiler thread SEGV on macOS; always build/run those targets with `-Doptimize=ReleaseSmall` (and never waste time debugging them under `lldb`).
    - **Doc boundaries**: one standalone `.md` per wave (`docs/自举执行计划/waves/wave-NNN.md`); update ONLY overview tables/indexes in `docs/自举执行计划/README.md` and `docs/自举执行计划/越界写法治理清单.md`.

---

## 3. Tiered Main-Agent Wave Closeout Checklists (Executed Directly by Orchestrator, Never Delegated)

Every wave closeout is executed **directly by the Orchestrator (main session)**—never delegated to a Codex closeout worker. Unless milestone Tier 2 closeout applies (every 5th wave, e.g. Wave 137 -> 142 -> 147, or changes touching allocators/perf/`<Store>` runtime/ABI), default to **Section 3.1 (Tier 1 Fast-Track)** (`ZXC_RESIDENT_GENERATOR=0` always set).

### 3.1 Tier 1 Fast-Track Closeout (Default Normal Waves, ~3–5 min)

1. **Static & Hygiene Checks**: `git diff --check`, `zig ast-check` on changed/new `.zig`, per-file `zxc fmt "$f" --check` & `zxc lint "$f"` (or `zxc fmt --write` if needed) outside `docs/`.
2. **Governance & PoW Gate**: Run `python3 skills/codex-executor/scripts/audit_wave.py --base <BASE_SHA> --wave-gate --check-serve` and require `AUDIT=PASS POW=PASS`. Record exact `audit_wave.py` stats for `wave-NNN.md`.
3. **Incremental Bootstrap (ONLY if `packages/{compiler,genz,core,lint}` changed)**:
    - Clean stale `.zig-cache/verification-tmp/waveNNN` and reuse warm compiler cache to build `waveNNN/stage1` -> 30s-bounded `main.json` smoke probe -> optionally `waveNNN/stage2` (if advancing pinned `stage0`).
    - Skip `stage3`, skip 8-manifest x 3-stage byte parity, skip 3-round cold `main` benchmark, and skip `stage0=""` seed build. (If only `cli`/`pkgs` changed, skip bootstrap builds completely.)
4. **Targeted Package Tests (`-Dgenerated-partitions=4`, warm cache)**:
    - Run ONLY affected package suites or directly impacted test subsets: `packages/compiler` (`zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE"`), `packages/pkgs` (`zig build ...`), `packages/cli` (`zig build test ...`), and only targeted `packages/test` steps directly touched by the wave (NEVER run the full `packages/test` matrix serially on Tier 1 waves, and NEVER chase micro-benchmarks inside feature/remediation waves).
    - Skip root `zig build`, `cli ReleaseSmall`, 0-partition `test-verification`, and the 3 Store suites unless `<Store>` runtime internals, public ABI, or external CLI commands changed.
5. **Cleanup & Docs**: Update `.zig-cache/.cleanup-keep` if a new `stage2` was pinned, clean temp wave dirs except pinned `stage2`, confirm zero `--serve` processes, write `docs/自举执行计划/waves/wave-NNN.md` and update overview indexes in `README.md` / `越界写法治理清单.md`.

### 3.2 Tier 2 Full Milestone Closeout (Every 5 Waves or Runtime/Perf Changes, 7 Steps)

Executed directly by the Orchestrator (main session) with baseline commit `<BASE_SHA>` and wave number `NNN`, running all 7 steps sequentially with `export ZXC_RESIDENT_GENERATOR=0`:

1. **Static & Lint Checks**:
    - `git diff --check`
    - `zig ast-check` on all modified/new `.zig` files under `packages/`
    - Per-file `zxc fmt "$f" --check` and `zxc lint "$f"` on all modified/new `.rx`/`.zx` files outside `docs/` (confirm zero new lint errors; verify any `rc=134` panics are pre-existing at `<BASE_SHA>`).
2. **Exact Apples-to-Apples Governance, Anti-Merge & Proof-of-Work Release Gate (`<BASE_SHA>` vs working tree)**:
    - Run `python3 skills/codex-executor/scripts/audit_wave.py --base <BASE_SHA> --wave-gate --check-serve` FIRST and require **`AUDIT=PASS POW=PASS`** (enforces `PROD_ZIG_NET <= -1000`, `MAX_SINGLE_ZIG_NET_ADD <= +50`, `SEED_ZIG_NET <= 0`, `EFF_RX_ZX >= +1500` net, `unref=0`, and `DELETED_PROD_ZIG >= 2` [or monolith exempt `PROD_ZIG_NET <= -1800` & `EFF_RX_ZX >= +1500`]; `RATIO` is observational only while the Orchestrator validates substantive workload & positive direction). Also measure across `packages/{cli,compiler,genz,core,pkgs,std}`: `mutable_opaque` (total & per-package), `opaque` (total & per-package), business `.d.zx` `export declare function` decls (excl. `packages/std`), RX `fn="host.*"`, `.store.rx` (total & non-cli), `.zx` `U32Buffer` (total & per-package), `void` ZX (authorized `$store` setters vs non-setter), zeroed invariants, and empty diff on protected directories. Fail immediately with `OUTCOME: failed` on any governance regression, single-file Zig bloat violation, or unmet PoW release gate.
3. **3-Stage Self-Compilation (`ReleaseSmall -Dgenerated-partitions=4`)**:
    - Clean stale `.zig-cache/verification-tmp/waveNNN/{stage1,stage2,stage3}`.
    - Build `stage1` from previous pinned `stage2`; run a 30s-bounded `packages/compiler/build/manifests/main.json` smoke probe on `waveNNN/stage1` BEFORE starting `stage2`.
    - Build `stage2` from `stage1`, then `stage3` from `stage2`.
    - Verify `shasum -a 256` of `stage1`, `stage2`, `stage3` (`stage2 == stage3`).
4. **Uncontested Cold `main` Benchmark & `PARITY_EXACT`**:
    - Benchmark previous `stage2` vs `waveNNN/stage2` sequentially (uncontested) on `packages/compiler/build/manifests/main.json`, recording wall/user/sys times and comparing against fixed baseline tolerance (single-stage <= +1.0s wall/CPU; cumulative <= +3.0s).
    - Diff all generated `.zig` files (excluding `.zxc-inputs`) and verify `PARITY_EXACT` (or report exact codegen diffs).
5. **Sequential Regression Suites** (`STAGE2=".../waveNNN/stage2/bin/zxc-bootstrap"`):
    - Root (`zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE2"`), Suite 1 (`packages/compiler` `stage0=""`), Suite 2 (`packages/compiler` `test`), Suite 3 (`packages/pkgs` `zig build`), Suite 4 (`packages/cli` `test`, 0 leaks), Suite 5 (`packages/cli` `ReleaseSmall`, refresh `fmt --check` & `lint`), Suite 6 (`packages/test` `test-verification`, NO `-Dgenerated-partitions=4`!; public 8/8, enum 74/74, CLI 20/20), and Store suites (`test-rx-store-loop`, `test-rx-memory-state`, `test-store-reclamation`).
6. **Artifact Cleanup (only after all suites & parity pass)**:
    - Update `.zig-cache/.cleanup-keep` to pin `.zig-cache/verification-tmp/waveNNN/stage2/bin/zxc-bootstrap` (replacing previous wave's `stage2`, preserving any fixed baseline entry).
    - Remove superseded wave dir and temporary `waveNNN` subdirs except `waveNNN/stage2` (NEVER delete `/tmp/codex-executor-runs`).
    - Confirm no `zxc-bootstrap --serve` processes remain (`NO_SERVE`).
7. **Wave Documentation**:
    - Write standalone `docs/自举执行计划/waves/wave-NNN.md` matching prior wave format.
    - Update ONLY overview tables/indexes in `docs/自举执行计划/README.md` (filling any pending commit SHA on previous wave if missing + adding Wave `NNN` row & totals) and `docs/自举执行计划/越界写法治理清单.md` (top summary table & Wave `NNN` index row).

---

## 4. Required Final Response Format

End your final message with:

```text
OUTCOME: succeeded | failed | blocked
SUMMARY: <1-3 sentences>
FILES_MODIFIED: <comma-separated paths or none>
VERIFICATION: <commands run and exact observed pass/fail or metrics>
BLOCKERS: <none or concrete blocker>
```
