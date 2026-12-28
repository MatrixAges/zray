# Plan 673: Implement `JU-2` (Template Stack-Buffer Concat + `digits2` LUT + `str_join` Scratch Placement + `Map`/`Set` 16B `UmbraStr` Key Slots)

## Track A: Template Stack Concat, `digits2` LUT & `str_join` Scratch Placement (`--owns packages/genz/src/analysis/{mem_runtime,types/definitions/mem.rx,types/definitions/runtime_needs.zx,templates,string_append,expressions/aggregate/execute,tasks/parallel/execute/dispatch_expr_ops_a.rx,tasks/parallel/execute/with_scratch.zx,functions/body/execute,uniqueness/order,lower_state}`)

- [x] Add `format_int: bool` to `MemNeeds` in `mem_runtime/program_needs_mem.zx` (wired in `mem.rx` & `runtime_needs.zx`) and emit private 200B `digits2` LUT + 128-bit `@Vector(4, u32)` SWAR `formatU64` + `pub inline fn formatInt(buf: *[24]u8, value: anytype) []const u8` in `mem_runtime/format_int*.zx`, replacing `std.fmt.printInt` in `templates/decimal.zx` and `string_append/emit_piece.zx`.
- [x] Implement template piece normalization (`templates/normalize.zx`: prune empty `""` literals, coalesce adjacent static literals, static-max length tracking), zero-alloc single-piece fast paths (`""`, single static literal, single `string`, single `bool`), single-int direct `formatInt` into caller stack buffer, and single-pass `total_len` + stack-buffer `[<=128]u8` / single-`alloc` `@memcpy` concat eliminating `std.mem.concat`.
- [x] Add sound escape-aware `stack_templates` selection in `uniqueness/order/placement/` + prologue hoisting of actually-used `zx_tpl_buf_<row>: [<cap>]u8 = undefined` buffers in `functions/body/execute/` (`<= 1024 B` cumulative cap per function, zero-alloc/static-bounded templates skip `zx_iteration_arena`, accurate `used_scratch` reporting in `with_scratch.zx`).
- [x] Relax `call_blocks` in `uniqueness/order/placement/cross_arena.zx` for pure/local non-`mut` calls returning `scalar_string` that satisfy `inputFreeSafe(source, callee)` so `str_join` uses per-iteration `zx_iteration_allocator`.

## Track B: `Map<string, V>` & `Set<string>` 16-Byte `UmbraStr` Key Slots (`--owns packages/genz/src/analysis/{map_runtime,growth/declarations/copy_map_exprs.zx,store/epoch/seal_seq_map_checks.zx}`)

- [x] Add 16B little-endian `UmbraStr` (`words: [2]u64`; `len: u32`, `s[0..4]`, `s[4..12]` inline or `ptr`) inside `zx.Map` when `K == []const u8` and endianness is `.little`, with `fromSlice`, `eql` (`word0` 64-bit short-circuit + `word1` `<= 12B` compare + `[4..n]` tail compare), `*const @This().asSlice()`, `copyKey`, `toStoredKey`, `eqlStoredKey`, and `hashStoredKey`.
- [x] Store `StoredKey` in `Entry.key` (`map_entry.zx`) and wire `toStoredKey` / `eqlStoredKey` / `hashStoredKey` across `map_runtime/` (`table/*`, `mutate/*`, `emit_literal.zx`) while keeping all public `Map`/`Set` method signatures taking `key: K` unchanged.
- [x] Optimize `promote_epoch_loop.zx` so `<= 12B` `UmbraStr` keys bypass `promoteFn`/Arena allocation (`> 12B` keys promote `[0..n]` slice and update `word1`), and update `copy_map_exprs.zx` (`copyKey`) + `seal_seq_map_checks.zx` (exclude `is_umbra_str` from `ct_k_comp`).

## Verification & Closeout

- [x] Rebuild `./zig-out/bin/zxc` (`ReleaseFast`) with pinned `stage0` (`w671-stage3`) and inspect `--emit-zig` outputs for `u64_to_str`, `str_join`, and `map_str_insert`.
- [x] Run `packages/compiler` tests, existing `packages/test` suites (including `ZXC_RT_SCRUB=1`), plus new edge-case regression tests (`test-ju2`: `formatInt` edges, `[128]u8` boundary & escaping/non-escaping templates, `UmbraStr` 0..64B keys & `<State>` epoch promotion).
- [x] Run isolated idle `BT-14` `--assert-target` benchmark gate (`7/7` rows pass time `<= 1.06x` & RSS `<= 1.50x`) and `stage1` `smoke_stage1.py` check.
- [x] Update `docs/todos_self_hosted.md` (`[x] JU-2`), `plan-673.md`, `wave-673.md`, `HANDOFF.md`, verify `AUDIT=PASS` & `REPO_RULES=PASS`, commit and push.
