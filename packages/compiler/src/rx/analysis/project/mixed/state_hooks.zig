const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Zx = @import("zx.zig");
const State = @import("state.zig");
const AppState = @import("../../app_state.zig");

const lower_rule = zx.facade.Operation(
    @import("generated_rx_analysis_facade"),
    "RxLowerStateHooks",
    "rx_lower_state_hooks",
);

const SliceMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "all_slices"));
const ReducerMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "all_reducers"));
const StateImportMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "state_imports"));
const SelectorImportMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "selector_imports"));
const ActionImportMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "action_imports"));
const ContextImportMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "context_imports"));
const ContextCalleeMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "context_callees"));

const SynthImport = struct {
    alias: []const u8,
    id: zx.ir.FunctionId,
    input_type: zx.ir.TypeId,
    output_type: zx.ir.TypeId,
};

pub fn compile(
    state: *State,
    cache: *frontend.project.ParseCache,
    index: usize,
    prepared: Zx.Prepared,
    destination: State.Finished.Destination,
) State.Error!void {
    state.owner = index;
    const temp = state.scratch.allocator();
    var scratch = zx.Arena.init(temp);

    defer scratch.deinit();

    var slice_count: usize = 0;
    var reducer_count: usize = 0;

    for (state.definitions) |def| {
        slice_count += def.slices.len;

        for (def.slices) |sl| reducer_count += sl.reducers.len;
    }

    const flat_slices = try temp.alloc(*const AppState.Slice, slice_count);
    const flat_reducers = try temp.alloc(*const AppState.SliceReducer, reducer_count);
    const all_slices = try temp.alloc(SliceMeta, slice_count);
    const all_reducers = try temp.alloc(ReducerMeta, reducer_count);
    var s_pos: usize = 0;
    var r_pos: usize = 0;

    for (state.definitions) |def| {
        for (def.slices) |*sl| {
            const first_r = r_pos;

            for (sl.reducers) |*r| {
                flat_reducers[r_pos] = r;

                all_reducers[r_pos] = .{
                    .name = r.name,
                    .is_extra = r.is_extra,
                    .has_payload = r.payload_type != null,
                    .payload_type = if (r.payload_type) |pt| @backingInt(pt) else null,
                };

                r_pos += 1;
            }

            flat_slices[s_pos] = sl;

            all_slices[s_pos] = .{
                .identity = sl.identity,
                .first_reducer = first_r,
                .reducer_count = sl.reducers.len,
            };

            s_pos += 1;
        }
    }

    const state_imports = try buildStateImports(temp, flat_slices, prepared.bindings.state_imports);
    const selector_imports = try buildSelectorImports(temp, flat_slices, prepared.bindings.selector_imports);
    const action_imports = try buildActionImports(temp, prepared.bindings.action_imports);
    const state_source_edges = try buildStateSourceEdges(temp, state, index, prepared.parsed);
    const context_pool = try collectFlatContexts(temp, state, prepared.bindings);
    const context_imports = try buildContextImports(temp, context_pool.items, prepared.bindings.context_imports);
    const context_callees = try buildContextCallees(temp, context_pool.items, prepared.bindings.context_callees);
    const orig_input_type = prepared.signature.signature.ports.input_type;
    const orig_input_void = @backingInt(orig_input_type) == @backingInt(frontend.types.scalarId(.void));

    const res = lower_rule.executeCanonical(temp, .{
        .source = prepared.source,
        .source_bytes = prepared.source,
        .state_source_edges = state_source_edges,
        .use_state_names = prepared.bindings.use_state_names,
        .use_selector_names = prepared.bindings.use_selector_names,
        .use_dispatch_names = prepared.bindings.use_dispatch_names,
        .use_context_names = prepared.bindings.use_context_names,
        .orig_input_void = orig_input_void,
        .all_slices = all_slices,
        .all_reducers = all_reducers,
        .state_imports = state_imports,
        .selector_imports = selector_imports,
        .action_imports = action_imports,
        .context_imports = context_imports,
        .context_callees = context_callees,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (res.diagnostic) |issue| {
        const offset: usize = @intCast(issue.offset);
        const loc = zx.source.locate(prepared.source, offset);

        return state.reject(.{ .offset = offset, .line = loc.line, .column = loc.column }, issue.code, issue.message);
    }

    const used_context_reqs = try state.allocator.alloc(State.ContextReq, res.used_contexts.len);

    for (res.used_contexts, used_context_reqs) |ctx_idx, *slot| {
        slot.* = context_pool.items[@intCast(ctx_idx)];
    }

    const path = state.graph.modules.items(.path)[index];
    const synths = try registerHelpers(temp, state, prepared.bindings.selector_imports, flat_reducers, res.helpers);
    const store_bindings = try buildStoreBindings(temp, flat_slices, res.used_slices);
    var f_bindings = try filterAndAppendHookBindings(temp, prepared.bindings.functions, synths);
    var lowered_src = res.lowered_source;
    var filtered_prepared = prepared;

    if (used_context_reqs.len != 0) {
        const base_aliases = prepared.signature.type_imports;
        const extra_count: usize = (if (orig_input_void) @as(usize, 0) else 1) + used_context_reqs.len;
        const next_aliases = try temp.alloc(zx.ir.Export, base_aliases.len + extra_count);

        @memcpy(next_aliases[0..base_aliases.len], base_aliases);

        var a_pos = base_aliases.len;

        if (!orig_input_void) {
            next_aliases[a_pos] = .{ .name = "__ZxOrigInput", .type_id = orig_input_type };
            a_pos += 1;
        }

        for (used_context_reqs, 0..) |req, k| {
            next_aliases[a_pos] = .{ .name = try std.fmt.allocPrint(temp, "__ZxCtx{d}", .{k}), .type_id = req.value_type };
            a_pos += 1;
        }

        filtered_prepared.signature.type_imports = next_aliases;
    }

    if (res.apply_source.len != 0) {
        const apply_synth = try compileApplyModule(temp, state, &scratch, path, filtered_prepared, flat_slices, f_bindings, store_bindings, res);

        f_bindings = try filterAndAppendHookBindings(temp, f_bindings, &.{apply_synth});

        if (std.mem.indexOf(u8, lowered_src, "// __ZX_APPLY_IMPORT__\n")) |p| lowered_src = try std.mem.concat(temp, u8, &.{ lowered_src[0..p], "import __zx_apply_fn from \"__zx_apply_fn\"\n", lowered_src[p + 23 ..] });
        if (std.mem.indexOf(u8, lowered_src, "// __ZX_APPLY_KEEP__\n")) |p| lowered_src = try std.mem.concat(temp, u8, &.{ lowered_src[0..p], res.apply_keep_line, lowered_src[p + 21 ..] });
    }

    var lowered_parsed = try frontend.parseModule(temp, lowered_src, path);

    defer lowered_parsed.deinit();

    if (lowered_parsed.diagnostic()) |issue| return Zx.diagnostic(state, lowered_src, issue);

    filtered_prepared.source, filtered_prepared.parsed, filtered_prepared.checked, filtered_prepared.bindings.functions = .{ lowered_src, &lowered_parsed, true, f_bindings };

    var outcome = try Zx.analyze(state, temp, temp, &scratch, true, filtered_prepared, store_bindings);

    if (outcome == .diagnostic) return Zx.diagnostic(state, lowered_src, outcome.diagnostic);

    if (res.apply_source.len != 0) {
        const handles = try temp.dupe([]const u8, outcome.analyzed.result.value.ir.stores.handles);
        var slot: usize = 0;

        for (res.used_slices, 0..) |u, u_idx| if (u.has_read or u.has_write) {
            handles[slot] = try std.fmt.allocPrint(temp, "__zx_apply:{d}{d}", .{ @intFromBool(u.has_write), @intFromBool(res.apply_conflicts[u_idx]) });
            slot += 1;
        };

        outcome.analyzed.result.value.ir.stores.handles = handles;
    }

    if (used_context_reqs.len != 0 and index == state.graph.entry) {
        for (used_context_reqs) |req| {
            if (req.default_program == null) {
                return state.reject(.{ .offset = 0, .line = 1, .column = 1 }, "capability", try std.fmt.allocPrint(state.allocator, "Context '{s}' requires an enclosing <Provider context=\"...\" value={{...}} /> or a default value", .{req.identity}));
            }
        }

        try compileEntryContextWrapper(temp, state, &scratch, path, prepared, outcome.analyzed, used_context_reqs, orig_input_type, destination);

        Zx.releaseSyntax(state, cache, index);

        return;
    }

    try Zx.link(state, outcome.analyzed, destination);

    if (used_context_reqs.len != 0) {
        if (destination.value.function.*) |fn_id| {
            try state.fn_contexts.put(state.allocator, fn_id, used_context_reqs);
            try state.fn_context_meta.put(state.allocator, fn_id, .{ .orig_input = orig_input_type, .wrap_kind = .struct_wrap });
        }
    }

    Zx.releaseSyntax(state, cache, index);
}

fn compileApplyModule(temp: std.mem.Allocator, state: *State, scratch: *zx.Arena, path: []const u8, prepared: Zx.Prepared, flat_slices: []const *const AppState.Slice, f_bindings: []const frontend.project.FunctionImport, store_bindings: @FieldType(frontend.Context, "stores"), res: anytype) State.Error!SynthImport {
    const txn_type = if (res.apply_has_txn) try probeTxnType(temp, state, path, prepared, f_bindings, store_bindings, res.lowered_source) else null;
    const base_n = prepared.signature.type_imports.len;
    const aliases = try temp.alloc(zx.ir.Export, base_n + res.apply_written_slices.len + @intFromBool(txn_type != null));

    @memcpy(aliases[0..base_n], prepared.signature.type_imports);

    for (res.apply_written_slices, 0..) |w_idx, k| aliases[base_n + k] = .{ .name = try std.fmt.allocPrint(temp, "__ZxApplySlice{d}", .{k}), .type_id = flat_slices[@intCast(res.used_slices[@intCast(w_idx)].slice_index)].state_type };
    if (txn_type) |tt| aliases[aliases.len - 1] = .{ .name = "__ZxApplyTxn", .type_id = tt };

    const apply_path = try std.fmt.allocPrint(state.allocator, "{s}::__zx_apply", .{path});
    var apply_parsed = try frontend.parseModule(temp, res.apply_source, apply_path);

    defer apply_parsed.deinit();

    if (apply_parsed.diagnostic()) |issue| return Zx.diagnostic(state, res.apply_source, issue);

    var apply_prep = prepared;
    const apply_bindings = try filterUnusedHelpers(temp, f_bindings, res.apply_source);
    apply_prep.source, apply_prep.parsed, apply_prep.checked = .{ res.apply_source, &apply_parsed, true };
    apply_prep.signature.type_imports, apply_prep.signature.signature.exports, apply_prep.signature.signature.constant_exports = .{ aliases, &.{}, &.{} };
    apply_prep.bindings.functions, apply_prep.bindings.published = .{ apply_bindings, &.{} };

    const outcome = try Zx.analyze(state, temp, temp, scratch, true, apply_prep, &.{});

    if (outcome == .diagnostic) return Zx.diagnostic(state, res.apply_source, outcome.diagnostic);

    var loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try Zx.link(state, outcome.analyzed, .{ .value = loaded.destination() });

    return .{ .alias = "__zx_apply_fn", .id = @fromBackingInt(loaded.function.?), .input_type = loaded.surface.input_type, .output_type = loaded.surface.output_type };
}

fn probeTxnType(temp: std.mem.Allocator, state: *State, path: []const u8, prepared: Zx.Prepared, f_bindings: []const frontend.project.FunctionImport, store_bindings: @FieldType(frontend.Context, "stores"), src: []const u8) State.Error!zx.ir.TypeId {
    var parsed = try frontend.parseModule(temp, src, path);

    defer parsed.deinit();

    if (parsed.diagnostic()) |issue| return Zx.diagnostic(state, src, issue);

    const p = try frontend.analyzeResolvedIn(temp, &parsed, .{ .types = state.types.items.view(), .nominal_types = state.types.origins.items.view(), .native_modules = state.native_modules.view(), .stores = store_bindings, .base_index = &state.types.base_index }, .{ .aliases = prepared.signature.type_imports, .constant_imports = prepared.signature.constant_imports, .imports = f_bindings, .functions = state.functions.view(), .verified_functions = state.verifiedFunctions(), .store_initializers = state.initializers.items, .generator_modules = if (prepared.bindings.generator_imports.len != 0) state.generator_modules.items else &.{}, .generator_imports = prepared.bindings.generator_imports });

    if (p.value == .diagnostic) return Zx.diagnostic(state, src, p.value.diagnostic);

    const map = state.types.appendAnalyzed(temp, temp, p.value.ir.types, p.nominal_types, state.types.items.count()) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else state.fail(.{ .offset = 0, .line = 1, .column = 1 }, "failed to merge apply txn type");

    for (p.value.ir.symbols.names, 0..) |nm, si| if (std.mem.eql(u8, nm, "__zx_txn")) return map[p.value.ir.symbols.types[si]];

    unreachable;
}

fn findSliceIndex(flat_slices: []const *const AppState.Slice, target: *const AppState.Slice) usize {
    for (flat_slices, 0..) |sl, idx| {
        if (sl == target or std.mem.eql(u8, sl.identity, target.identity)) return idx;
    }

    unreachable;
}

fn filterUnusedHelpers(alloc: std.mem.Allocator, bindings: []const frontend.project.FunctionImport, src: []const u8) ![]const frontend.project.FunctionImport {
    const out = try alloc.alloc(frontend.project.FunctionImport, bindings.len);
    var n: usize = 0;

    for (bindings) |b| if (!std.mem.startsWith(u8, b.name, "__zx_") or std.mem.indexOf(u8, src, b.name) != null) {
        out[n], n = .{ b, n + 1 };
    };

    return out[0..n];
}

fn buildStateImports(alloc: std.mem.Allocator, flat_slices: []const *const AppState.Slice, imports: anytype) ![]const StateImportMeta {
    const out = try alloc.alloc(StateImportMeta, imports.len);

    for (imports, out) |imp, *slot| {
        slot.* = .{ .local_name = imp.local_name, .slice_index = findSliceIndex(flat_slices, imp.slice) };
    }

    return out;
}

fn buildSelectorImports(alloc: std.mem.Allocator, flat_slices: []const *const AppState.Slice, imports: anytype) ![]const SelectorImportMeta {
    const out = try alloc.alloc(SelectorImportMeta, imports.len);

    for (imports, out, 0..) |imp, *slot, idx| {
        slot.* = .{
            .local_name = imp.local_name,
            .slice_index = findSliceIndex(flat_slices, imp.slice),
            .selector_index = idx,
            .has_arg = imp.selector.arg_type != null,
        };
    }

    return out;
}

fn buildActionImports(alloc: std.mem.Allocator, imports: anytype) ![]const ActionImportMeta {
    const out = try alloc.alloc(ActionImportMeta, imports.len);

    for (imports, out) |imp, *slot| {
        slot.* = .{
            .local_name = imp.local_name,
            .action_type = imp.action.action_type,
            .has_payload = imp.action.payload_type != null,
            .payload_type = if (imp.action.payload_type) |pt| @backingInt(pt) else null,
        };
    }

    return out;
}

fn buildStateSourceEdges(alloc: std.mem.Allocator, state: *const State, index: usize, parsed: *const frontend.project.ParseCache.ModuleResult) ![]const bool {
    const import_count: usize = switch (parsed.*) {
        .native => |native| native.value.parsed.output.imports.len,
        .indexed => |indexed| indexed.output.imports.len,
    };

    const edges = state.graph.modules.items(.dependencies)[index];
    const out = try alloc.alloc(bool, import_count);

    for (0..import_count) |i| {
        out[i] = i < edges.len and edges[i].target == .source and edges[i].target.source >= state.graph.sources.rx_end;
    }

    return out;
}

fn registerHelpers(
    temp: std.mem.Allocator,
    state: *State,
    selector_imports: anytype,
    flat_reducers: []const *const AppState.SliceReducer,
    helpers: anytype,
) ![]const SynthImport {
    const out = try temp.alloc(SynthImport, helpers.len);

    for (helpers, out) |h, *slot| {
        const prog, const name_prefix = if (h.is_selector) blk: {
            const sel = selector_imports[@intCast(h.target_index)].selector;

            break :blk .{ sel.program, sel.name };
        } else blk: {
            const red = flat_reducers[@intCast(h.target_index)];

            break :blk .{ red.program, red.name };
        };

        const fn_slot = state.functions.count();
        var func = frontend.functionFromProgram(prog);

        func.file_name = try std.fmt.allocPrint(state.allocator, "{s}::{d}", .{ name_prefix, fn_slot });

        try state.functions.append(state.allocator, func);

        slot.* = .{
            .alias = h.alias,
            .id = @fromBackingInt(@as(u32, @intCast(fn_slot))),
            .input_type = prog.input_type,
            .output_type = prog.output_type,
        };
    }

    return out;
}

fn buildStoreBindings(
    temp: std.mem.Allocator,
    flat_slices: []const *const AppState.Slice,
    used_slices: anytype,
) ![]std.meta.Child(@FieldType(frontend.Context, "stores")) {
    var active_count: usize = 0;

    for (used_slices) |u| {
        if (u.has_read or u.has_write) active_count += 1;
    }

    const store_bindings = try temp.alloc(std.meta.Child(@FieldType(frontend.Context, "stores")), active_count);
    var slot: usize = 0;

    for (used_slices, 0..) |u, u_idx| {
        if (!u.has_read and !u.has_write) continue;

        const sl = flat_slices[@intCast(u.slice_index)];

        store_bindings[slot] = .{
            .handle = try std.fmt.allocPrint(temp, "$__state_{d}", .{u_idx}),
            .path = sl.identity,
            .type_id = sl.state_type,
            .readable = u.has_read,
            .writable = u.has_write,
        };

        slot += 1;
    }

    return store_bindings;
}

fn filterAndAppendHookBindings(
    alloc: std.mem.Allocator,
    bindings: []const frontend.project.FunctionImport,
    synths: []const SynthImport,
) ![]const frontend.project.FunctionImport {
    var keep: usize = 0;

    for (bindings) |b| {
        if (!isDroppedStateHookIntrinsic(b.intrinsic)) keep += 1;
    }

    if (keep == bindings.len and synths.len == 0) return bindings;

    const out = try alloc.alloc(frontend.project.FunctionImport, keep + synths.len);
    var pos: usize = 0;

    for (bindings) |b| {
        if (!isDroppedStateHookIntrinsic(b.intrinsic)) {
            out[pos] = b;
            pos += 1;
        }
    }

    for (synths) |s| {
        out[pos] = .{
            .name = s.alias,
            .namespace = null,
            .id = s.id,
            .input_type = s.input_type,
            .output_type = s.output_type,
            .intrinsic = null,
        };

        pos += 1;
    }

    return out;
}

fn findOrAppendContext(pool: *std.ArrayList(State.ContextReq), alloc: std.mem.Allocator, req: State.ContextReq) !u64 {
    for (pool.items, 0..) |existing, i| {
        if (std.mem.eql(u8, existing.identity, req.identity)) return @intCast(i);
    }

    const pos: u64 = @intCast(pool.items.len);

    try pool.append(alloc, req);

    return pos;
}

fn collectFlatContexts(alloc: std.mem.Allocator, state: *const State, bindings: Zx.Imports) !std.ArrayList(State.ContextReq) {
    var pool: std.ArrayList(State.ContextReq) = .empty;

    for (state.definitions) |def| {
        for (def.contexts) |ctx| {
            _ = try findOrAppendContext(&pool, alloc, .{
                .identity = ctx.identity,
                .value_type = ctx.value_type,
                .default_program = ctx.default_program,
            });
        }
    }

    for (bindings.context_imports) |imp| {
        _ = try findOrAppendContext(&pool, alloc, .{
            .identity = imp.context.identity,
            .value_type = imp.context.value_type,
            .default_program = imp.context.default_program,
        });
    }

    for (bindings.context_callees) |callee| {
        for (callee.contexts) |req| {
            _ = try findOrAppendContext(&pool, alloc, req);
        }
    }

    return pool;
}

fn buildContextImports(alloc: std.mem.Allocator, pool: []const State.ContextReq, imports: []const Zx.ContextImport) ![]const ContextImportMeta {
    const out = try alloc.alloc(ContextImportMeta, imports.len);

    for (imports, out) |imp, *slot| {
        const idx = for (pool, 0..) |c, i| {
            if (std.mem.eql(u8, c.identity, imp.context.identity)) break @as(u64, @intCast(i));
        } else unreachable;

        slot.* = .{ .local_name = imp.local_name, .context_index = idx };
    }

    return out;
}

fn buildContextCallees(alloc: std.mem.Allocator, pool: []const State.ContextReq, callees: []const Zx.ContextCalleeImport) ![]const ContextCalleeMeta {
    const out = try alloc.alloc(ContextCalleeMeta, callees.len);

    for (callees, out) |callee, *slot| {
        const indices = try alloc.alloc(u64, callee.contexts.len);

        for (callee.contexts, indices) |req, *id_slot| {
            id_slot.* = for (pool, 0..) |c, i| {
                if (std.mem.eql(u8, c.identity, req.identity)) break @as(u64, @intCast(i));
            } else unreachable;
        }

        slot.* = .{
            .local_name = callee.local_name,
            .orig_input_void = callee.orig_input_void,
            .context_indices = indices,
        };
    }

    return out;
}

fn compileEntryContextWrapper(
    temp: std.mem.Allocator,
    state: *State,
    scratch: *zx.Arena,
    path: []const u8,
    prepared: Zx.Prepared,
    inner_analyzed: Zx.Analyzed,
    reqs: []const State.ContextReq,
    orig_input_type: zx.ir.TypeId,
    destination: State.Finished.Destination,
) State.Error!void {
    var inner_loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try Zx.link(state, inner_analyzed, .{ .value = inner_loaded.destination() });

    const inner_fn_id: zx.ir.FunctionId = @fromBackingInt(inner_loaded.function.?);
    const orig_output_type = prepared.signature.signature.ports.output_type;
    const void_id = @backingInt(frontend.types.scalarId(.void));
    const orig_input_void = @backingInt(orig_input_type) == void_id;
    const orig_output_void = @backingInt(orig_output_type) == void_id;
    var buf: std.ArrayList(u8) = .empty;
    var wrap_bindings: std.ArrayList(frontend.project.FunctionImport) = .empty;

    try buf.appendSlice(temp, "import __zx_ctx_inner from \"__zx_ctx_inner\"\n");

    try wrap_bindings.append(temp, .{
        .name = "__zx_ctx_inner",
        .namespace = null,
        .id = inner_fn_id,
        .input_type = inner_loaded.surface.input_type,
        .output_type = inner_loaded.surface.output_type,
        .intrinsic = null,
    });

    for (reqs, 0..) |req, k| {
        const def_id = try state.ensureContextDefaultFn(req);
        const alias = try std.fmt.allocPrint(temp, "__zx_ctx_def_{d}", .{k});

        try buf.appendSlice(temp, try std.fmt.allocPrint(temp, "import {s} from \"{s}\"\n", .{ alias, alias }));

        try wrap_bindings.append(temp, .{
            .name = alias,
            .namespace = null,
            .id = def_id,
            .input_type = frontend.types.scalarId(.void),
            .output_type = req.value_type,
            .intrinsic = null,
        });
    }

    if (!orig_input_void and !orig_output_void) {
        try buf.appendSlice(temp, "import type { __ZxEntryIn, __ZxEntryOut } from \"__zx_entry_types\"\n");
    } else if (!orig_input_void) {
        try buf.appendSlice(temp, "import type { __ZxEntryIn } from \"__zx_entry_types\"\n");
    } else if (!orig_output_void) {
        try buf.appendSlice(temp, "import type { __ZxEntryOut } from \"__zx_entry_types\"\n");
    }

    try buf.appendSlice(temp, "export type Input = ");
    try buf.appendSlice(temp, if (orig_input_void) "void\n" else "__ZxEntryIn\n");
    try buf.appendSlice(temp, "export type Output = ");
    try buf.appendSlice(temp, if (orig_output_void) "void\n" else "__ZxEntryOut\n");
    try buf.appendSlice(temp, "export default function (in: Input): Output {\n");
    try buf.appendSlice(temp, if (orig_output_void) "    __zx_ctx_inner({ " else "    return __zx_ctx_inner({ ");

    if (!orig_input_void) {
        try buf.appendSlice(temp, "__zx_in: in, ");
    }

    for (0..reqs.len) |k| {
        if (k != 0) try buf.appendSlice(temp, ", ");
        try buf.appendSlice(temp, try std.fmt.allocPrint(temp, "__zx_ctx_{d}: __zx_ctx_def_{d}()", .{ k, k }));
    }

    try buf.appendSlice(temp, " })\n}\n");

    const wrap_src = buf.items;
    const wrap_path = try std.fmt.allocPrint(state.allocator, "{s}::__zx_ctx_entry", .{path});
    var wrap_parsed = try frontend.parseModule(temp, wrap_src, wrap_path);

    defer wrap_parsed.deinit();

    if (wrap_parsed.diagnostic()) |issue| return Zx.diagnostic(state, wrap_src, issue);

    const wrap_aliases = try temp.alloc(zx.ir.Export, @intFromBool(!orig_input_void) + @intFromBool(!orig_output_void));
    var a_idx: usize = 0;

    if (!orig_input_void) {
        wrap_aliases[a_idx] = .{ .name = "__ZxEntryIn", .type_id = orig_input_type };
        a_idx += 1;
    }

    if (!orig_output_void) {
        wrap_aliases[a_idx] = .{ .name = "__ZxEntryOut", .type_id = orig_output_type };
        a_idx += 1;
    }

    var wrap_prep = prepared;
    wrap_prep.source, wrap_prep.parsed, wrap_prep.checked = .{ wrap_src, &wrap_parsed, true };
    wrap_prep.signature.type_imports = wrap_aliases[0..a_idx];
    wrap_prep.signature.constant_imports = &.{};
    wrap_prep.signature.signature.exports, wrap_prep.signature.signature.constant_exports = .{ prepared.signature.signature.exports, prepared.signature.signature.constant_exports };
    wrap_prep.bindings.functions, wrap_prep.bindings.published, wrap_prep.bindings.generator_imports = .{ wrap_bindings.items, &.{}, &.{} };

    const wrap_outcome = try Zx.analyze(state, temp, temp, scratch, true, wrap_prep, &.{});

    if (wrap_outcome == .diagnostic) return Zx.diagnostic(state, wrap_src, wrap_outcome.diagnostic);
    try Zx.link(state, wrap_outcome.analyzed, destination);
}

fn isDroppedStateHookIntrinsic(intrinsic: anytype) bool {
    const tag = intrinsic orelse return false;

    return tag == .useState or tag == .useSelector or tag == .useDispatch or tag == .useContext;
}
