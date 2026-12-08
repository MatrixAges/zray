# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 195 = `Stage 4B` / `S4-B1` Part 1 Pilot)
> **Baseline Commit**: pending Wave 195 push on `master` (parent: `35b915bd9`, Wave 194)
> **Pinned Stage0 Generator**: `.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap` (`w192-stage2`, preserved alongside `stage2c-clean-stage2` and `wave146-stage2`)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md` progress:
    - **Stage 0, 1A, 1B, 2A, 2B, 2C, `100x` Cold/Warm Compile Architecture (`Phase A1/A2/B1/B2/C1/C2`), Stage 3A, 3B, 3C, and Stage 4A (`S4-A1` + `S4-A2`)**: **`[x]` COMPLETE**.
    - **In Progress — `Stage 4B` (`S4-B1`)**: Built-in `Map<K, V>` & `Set<K>` (`[ ]` — Part 1 Pilot landed; Part 2 remains).
    - **Remaining before self-hosting (`docs/todos_self_hosted.md`)**:
        1. **`Stage 4B` (`S4-B1` Part 2)**: Complete remaining `S4-B1` items before checking `[x]` in `docs/todos_diagnosis.md`.
        2. **`Stage 4C` (`S4-D4`)**: Structured concurrency (`task.all(list)` / `task.race(list)` + nursery join-or-cancel).
    - Strict rule: **Do NOT start any Zig deletion from `docs/todos_self_hosted.md` until all remaining items in `docs/todos_diagnosis.md` (`S4-B1`, `S4-D4`) are `[x]`.**

## 2. Wave 195 Summary (`Stage 4B` / `S4-B1` Part 1 Pilot)

- **Core, Frontend, Semantic, Analyzer, IR, Ownership, Backends & N-API Boundary (`ir_version = 39`)**:
    - Added `Kind.Map`, `Kind.Set`, `ExpressionKind.Map`, `SequenceKind.Map`, and `CollectionKind.{MapGet, MapHas, MapSet, MapDelete, SetAdd, SetHas, SetDelete}` in `packages/core`.
    - Added multi-arg generic type parsing (`Map<K, V>`, `Set<K>`), deterministic `hashable_key.zx` validation, `Map.empty()`/`Set.empty()` contextual construction, `.size` (`ExpressionKind.Length` -> `u64`), and `Map.{get,has,set,delete}` + `Set.{has,add,delete}` analyzer/IR/ownership/backend support, plus `.map`/`.set` unsupported-boundary handling in `packages/napi/src/declarations.zig`.
- **Genz Lowering & Structured `ZxMap`/`ZxSet` AST Codegen (`packages/genz`)**:
    - Lowered `Kind.Map(K, V)` -> `ZxMap(K, V)` and `Kind.Set(K)` -> `ZxSet(K)` uniformly across ABI/State/View; updated `packages/genz/src/analysis/` (`types/`, `uniqueness/`, `state/`, `capability/`, `host/`, `iteration/`, `store/epoch/`).
    - Added `packages/genz/src/zx/map_runtime.zig` emitting structured AST (`node.Storage`, zero `RawCode` / `@ptrCast` / `op_switch`) gated on `programHasMaps(program)`, with deterministic insertion-ordered `entries`, 1-byte `ctrl` open addressing, zero-tombstone backward-shift deletion, safe `exclusive = false` COW updates, and Zig 0.17.1 `@typeInfo(T).@"struct".field_names` composite key hashing/equality.
- **Verification**:
    - `smoke_stage1.py` (`w195-stage1`): `wall=6.00s max_rss=239MB bin=11.99MB` (`STAGE1_SMOKE=PASS`).
    - `packages/test` (`test-map-set`): `5/5 tests passed` (`Map<string, u64>` CRUD, COW snapshot & `programHasMaps` gating, `CompositeKey` + 1,000-entry insert/rehash/delete, `Set<string>`/`Set<u64>`, 9 negative compile diagnostics).
    - `packages/compiler` (`test`: `380/380`, `test-rx` `-Dgenerated-partitions=0`: `39/39`) & `packages/cli` (`build`: `69/69 steps`, `test`: `35/35`): all PASS.

## 3. Next Wave Recommended Target (Wave 196 = `Stage 4B` / `S4-B1` Part 2 Completion)

- Finish the remaining `S4-B1` items and check `[x]` in `docs/todos_diagnosis.md`:
    1. **`#{k: v, ...}` map literal syntax**: lexer/parser (`#` + `{`), semantic key validation, analyzer, `ExpressionKind.Map` non-empty `SequenceKind.Map` emission, ownership/uniqueness, and `map_runtime.zig` literal lowering (`Map.fromEntries` / pre-sized builder).
    2. **Uniqueness in-place optimization & `--warn-loop-copy`**: track `Map`/`Set` buffer slot exclusivity in `genz/src/analysis/uniqueness` (`MapSet`/`MapDelete`/`SetAdd`/`SetDelete` in-place `exclusive = true` when unique, COW fallback when shared/borrowed) and emit `warning[perf-loop-copy]` for aliased `Map`/`Set` updates inside loops; verify with CountingAllocator tests (linear `set`/`add`/`delete` in loops vs shared snapshot safety).
    3. **Collection views & Set algebra + `<Store>`**: `map.keys()`, `map.values()`, `map.entries()`, `set.values()`, `set.union(other)`, `set.intersect(other)`, `set.diff(other)`, plus `<Store>` epoch promotion / `.store.rx` integration and SMT/verification bounds alignment (`verification/`), keeping `smoke_stage1.py` within `<= 1200MB / <= 12s / <= 13MB`.
    4. Do NOT check `[x]` on `S4-B1` until all `S4-B1` Part 2 criteria pass (including CountingAllocator exclusivity tests and `--warn-loop-copy` coverage); after `S4-B1` `[x]`, next wave will tackle **`Stage 4C` (`S4-D4`: structured concurrency)**.
