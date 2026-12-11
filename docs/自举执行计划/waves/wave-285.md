# Wave 285: Compiler Loop-State Cross-Field Alias & Implicit-COW Transfer Soundness Fix

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Focused compiler ownership-audit correctness wave (`PROD_ZIG +0/-0 NET=+0`, `MAX_SINGLE=+0`, `SEED_NET=0`, `unref=0`, `micro_wrap=0`)

## 1. Root Cause & Transfer Qualification Fix

- **Gap exposed in `packages/compiler/src/rx/syntax/document/links.zx` (Wave 283)**: `transfer/reference_step.zx` previously returned `{ done: true, valid: true }` unconditionally for `Definition.Carried` (loop state references), and `transfer/qualify.zx` returned `true` unconditionally for `ExpressionKind.Iteration` / `TransformKind.Reduce`. When two loop state fields shared the same seed collection (`loop({ row: 0, first: zeros, next: zeros }, ...)`) or a loop mutated an outer-live collection, `plan.transfers` falsely marked both fields as exclusively transferred (`ZXC_CHECK_OWNERSHIP=1` reported `total=0`).
- **Fix in `packages/genz/src/analysis/uniqueness/function/transfer/`**:
    - Added [repetition_targets.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/repetition_targets.zx) (`77` lines): resolves `Iteration` / `Reduce` initial value, body expression, and loop condition read safety (`observe: true` on `cond_sym`).
    - Added [terminal_step.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/terminal_step.zx) (`78` lines): extracted leaf expression handling from `qualify.zx`.
    - Added zero-allocation coinductive checker [empty_walk.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/empty_walk.zx) (`230` lines) + [empty_origin.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/empty_origin.zx) (`28` lines) so provably zero-storage empty collections (`[]` / `{}` / object-of-empties, including bounded loop-carried empties like `describe.zx`) bypass `crosses` / `usage` / `rep.valid` rejections without heap worklist allocation (gating `emptyOrigin` strictly to rejection paths kept `smoke_stage1` peak RSS at `256 MB`, avoiding a `1999 MB` worklist-allocation spike observed during initial prototyping).
    - Updated [reference_step.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/reference_step.zx) (`160` lines), [qualify.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/qualify.zx) (`216` lines), and [build.zx](../../../packages/genz/src/analysis/uniqueness/function/transfer/build.zx) (`202` lines) so `Definition.Carried`, `ExpressionKind.Iteration`, and `Transform(Reduce)` trace initializers, conditions, and loop bodies via `repetitionTargets`.

## 2. Genuine & Latent Ownership Aliasing Sites Closed Across Workspace (`15` Files -> `total=0`)

Auditing all workspace manifests surfaced `0` false positives and **`15`** genuine implicit-COW / shared-seed aliasing sites (including **`4`** real compiler aliasing bugs in `placement_retained.zx`, `demand/group.zx`, `solve/done_out.zx`, and `hardware/construction/lower/block.zx`), all closed cleanly:

- **Zero-copy decoupling (`9` files)**:
    - [mutates.zx](../../../packages/genz/src/analysis/iteration/buffers/mutates.zx): passed `types: in.types, expressions: in.expressions` instead of `source: in` (removing accidental `roots` overlap).
    - [fields.zx](../../../packages/compiler/src/zx/analysis/analyzer/expressions/utilities/building/fields.zx): passed `target`, `names`, `span` fields into the loop instead of `input: in` (removing `state` overlap).
    - [slice_type.zx](../../../packages/genz/src/analysis/growth/declarations/slice_type.zx): hoisted `fields_first` length read before the `fields` loop and copied `in.fields` where `slice_type.state` spread overlaps.
    - [apply.zx](../../../packages/genz/src/analysis/inline/sroa/apply.zx): collected the small `arg_values: u32[]` list in `created` instead of passing `exprs` into `bound` alongside `updated_state`.
    - [append_inline.zx](../../../packages/compiler/src/rx/analysis/program/lower/append_inline.zx): merged `next_sym` and `builder` matches into a single `match` consuming `in.builder` exclusively on both paths.
    - [group.zx](../../../packages/compiler/src/backends/zig/partition/demand/group.zx): separated shared `seed` into distinct `counts_seed`, `starts_seed`, and `order_seed` literals across the three mutating loops.
    - [block.zx](../../../packages/compiler/src/backends/hardware/construction/lower/block.zx): removed redundant `env: saved` in `Stage 0` branch setup and copied `res.state.env` before `Destructure` in-place `p.env[sym] = ...` mutation so stack-saved `f.saved_env` frames cannot alias.
    - [sorting/body.zx](../../../packages/compiler/src/zx/analysis/analyzer/collections/sorting/body.zx): hoisted `body_type` read before `bound_initial`.
    - [collect.zx](../../../packages/genz/src/analysis/state/borrowing/collect.zx): replaced loop-state `empty_u32` alias with a fresh `reset_constructed: u32[] = []`.
- **Independent buffers / copy decoupling (`6` files)**:
    - [merge.zx](../../../packages/lint/src/source/merge.zx): `out: copy(in.ordered)` while reading `in.ordered`.
    - [cold_revise.zx](../../../packages/genz/src/analysis/uniqueness/program/cold_revise.zx): `copy(input_stamps_in)` / `copy(output_stamps_in)` for `.with(...)` passes.
    - [done_out.zx](../../../packages/compiler/src/rx/analysis/inference/solve/done_out.zx): `copy(core_kinds)` and `copy(core_arguments)` when `resolved_nodes` mutates them in place.
    - [placement_retained.zx](../../../packages/genz/src/analysis/uniqueness/order/placement_retained.zx): gave `roots` loop a separate `expressions.kinds.map(kind => false)[0]` buffer instead of aliasing `links.crosses`.
    - [relocate/window.zx](../../../packages/compiler/src/rx/analysis/project/mixed/relocate/window.zx): replaced `memory.borrowU32Range` slices into mutated `type_range` / `function_range` with `sequentialIds(base, count)`.
    - [aggregate.zx](../../../packages/genz/src/analysis/iteration/conversion/emit/aggregate.zx): split `Operation.Object` (copying `in.state.fields` cleanly) from tuple lowering (zero-copy `empty_values`).

## 3. Regression Tests & Verification

- **Added `5` regression tests in [returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)**:
    - Cross-field loop initial-state alias (`first: zeros, next: zeros` direct and `links.zx`-style nested loops) rejected; `copy(zeros)` decoupling passes static audit + runtime test (`4321`).
    - Constant empty collections in loop state, multi-branch `describe`-style loops, and loop captures pass static audit (`0`) + runtime test (`10`).
    - Read-only shared loop fields pass static audit (`0`) + runtime (`14`); mixed read-only + mutated fields reject (`>= 1`).
    - Outer-live loop seed (`out = loop(xs, ...); return out + xs`) rejects (`>= 1`).
    - Loop-body introduced alias (`s.a = s.b`) rejects when `s.b` stays live and passes (`0` + runtime `19`) when `s.b` is replaced.
- **Metrics & Checks (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `stage0=w280-stage3`)**:
    - `scripts/smoke_stage1.py` (`w285-stage1`): **`wall=11.96s, max_rss=256MB, bin=11.25MB` (`STAGE1_SMOKE=PASS`)**.
    - `ZXC_CHECK_OWNERSHIP=1` (`w285-stage1`): **`[ownership-audit] total=0`** across `main`, `execution`, `io`, `host`, and `cli`.
    - Tier 1 suites: `packages/test` (`test-ownership-contracts`, `test-rx-inference`, `test-module-graphs`, `test-private-functions`, `test-walk`, `test-collections-find-append`), `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`), `packages/pkgs` (`zig build`): all exited `0`.
    - Formatting & Rules: `22`-file `zxc fmt --check` clean, `REPO_RULES=PASS`, `AUDIT=PASS`.
