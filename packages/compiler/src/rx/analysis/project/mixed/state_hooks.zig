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

    const res = lower_rule.executeCanonical(temp, .{
        .source = prepared.source,
        .source_bytes = prepared.source,
        .state_source_edges = state_source_edges,
        .use_state_names = prepared.bindings.use_state_names,
        .use_selector_names = prepared.bindings.use_selector_names,
        .use_dispatch_names = prepared.bindings.use_dispatch_names,
        .all_slices = all_slices,
        .all_reducers = all_reducers,
        .state_imports = state_imports,
        .selector_imports = selector_imports,
        .action_imports = action_imports,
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

    const synths = try registerHelpers(temp, state, prepared.bindings.selector_imports, flat_reducers, res.helpers);
    var lowered_parsed = try frontend.parseModule(temp, res.lowered_source, state.graph.modules.items(.path)[index]);

    defer lowered_parsed.deinit();

    if (lowered_parsed.diagnostic()) |issue| {
        return Zx.diagnostic(state, res.lowered_source, issue);
    }

    const store_bindings = try buildStoreBindings(temp, flat_slices, res.used_slices);
    var filtered_prepared = prepared;
    filtered_prepared.source = res.lowered_source;
    filtered_prepared.parsed = &lowered_parsed;
    filtered_prepared.checked = true;
    filtered_prepared.bindings.functions = try filterAndAppendHookBindings(temp, prepared.bindings.functions, synths);

    const outcome = try Zx.analyze(state, temp, temp, &scratch, true, filtered_prepared, store_bindings);

    if (outcome == .diagnostic) {
        return Zx.diagnostic(state, res.lowered_source, outcome.diagnostic);
    }

    try Zx.link(state, outcome.analyzed, destination);

    Zx.releaseSyntax(state, cache, index);
}

fn findSliceIndex(flat_slices: []const *const AppState.Slice, target: *const AppState.Slice) usize {
    for (flat_slices, 0..) |sl, idx| {
        if (sl == target or std.mem.eql(u8, sl.identity, target.identity)) return idx;
    }

    unreachable;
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

fn isDroppedStateHookIntrinsic(intrinsic: anytype) bool {
    const tag = intrinsic orelse return false;

    return tag == .useState or tag == .useSelector or tag == .useDispatch;
}
