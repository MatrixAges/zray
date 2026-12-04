const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const State = @import("state.zig");
const history = @import("../history.zig");
const Surface = @import("frontend").project.artifact.source_link.Surface;

pub fn surfaceLayout(comptime L: type) *const L {
    const E, const C, const I, const M = .{ std.meta.Elem(@FieldType(Surface, "exports")), std.meta.Elem(@FieldType(Surface, "constant_exports")), std.meta.Elem(@FieldType(Surface, "store_initializers")), std.meta.Elem(@FieldType(Surface, "members")) };

    return comptime &L{
        .input_type = @offsetOf(Surface, "input_type"), .output_type = @offsetOf(Surface, "output_type"),
        .exports = &.{ .offset = @offsetOf(Surface, "exports"), .width = @sizeOf(E), .id = @offsetOf(E, "type_id"), .name = @offsetOf(E, "name") },
        .constants = &.{ .offset = @offsetOf(Surface, "constant_exports"), .width = @sizeOf(C), .type_id = @offsetOf(C, "type_id"), .name = @offsetOf(C, "name"), .value = @offsetOf(C, "value") },
        .initializers = &.{ .offset = @offsetOf(Surface, "store_initializers"), .width = @sizeOf(I) },
        .members = &.{ .offset = @offsetOf(Surface, "members"), .width = @sizeOf(M), .namespace = @offsetOf(M, "namespace"), .name = @offsetOf(M, "name"), .id = @offsetOf(M, "id"), .input_type = @offsetOf(M, "input_type"), .output_type = @offsetOf(M, "output_type"), .intrinsic = @offsetOf(M, "intrinsic") },
    };
}

pub fn initializerLayout(comptime Init: type) *const Init {
    const I = std.meta.Elem(@FieldType(Surface, "store_initializers"));

    return comptime &Init{ .stride = @sizeOf(I), .identity_offset = @offsetOf(I, "identity"), .function_id = @offsetOf(I, "function"), .schema_version = @offsetOf(I, "schema_version"), .little_endian = @import("builtin").target.cpu.arch.endian() == .little };
}

pub fn onAnalyzed(r: anytype, state: *const State, index: usize) void {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedCutoffAnalyze", "rx_mixed_cutoff_analyze");
    const Input = std.meta.Child(rule.Input);
    const PrevAbi, const SurfAbi, const TypeAbi = .{ std.meta.Child(@typeInfo(@FieldType(Input, "previous")).optional.child), std.meta.Child(@typeInfo(@FieldType(Input, "surface")).optional.child), std.meta.Child(@FieldType(Input, "types")) };
    const cur_types, const fns, const prev = .{ ir.TypeTable.borrow(TypeAbi, state.types.items.view()), state.functions.view(), if (r.cutoff_enabled) r.previous else null };
    const cur_surf: SurfAbi = if (state.finished.present[index]) .{ .bytes = std.mem.asBytes(&state.finished.surfaces[index]), .function = state.finished.functions[index] } else undefined;
    const prev_types = if (prev) |p| ir.TypeTable.borrow(TypeAbi, p.types) else undefined;
    const prev_surf: SurfAbi = if (prev) |p| (if (p.finished.present[index]) .{ .bytes = std.mem.asBytes(&p.finished.surfaces[index]), .function = p.finished.functions[index] } else undefined) else undefined;
    const prev_arg: PrevAbi = if (prev) |p| .{ .digest = &p.interface_digests[index], .present = p.finished.present[index], .surface = if (p.finished.present[index]) &prev_surf else null, .types = &prev_types, .type_map_len = r.local_to_global_type.len, .func_map_len = r.local_to_global_func.len, .type_map = r.local_to_global_type } else undefined;
    var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

    defer arena.deinit();

    const res = rule.executeIn(arena.allocator(), &.{ .present = state.finished.present[index], .surface = if (state.finished.present[index]) &cur_surf else null, .layout = surfaceLayout(std.meta.Child(@FieldType(Input, "layout"))), .initializers = initializerLayout(std.meta.Child(@FieldType(Input, "initializers"))), .types = &cur_types, .functions = &.{ .files = fns.files, .input_types = fns.input_types, .output_types = fns.output_types, .ownership = std.mem.sliceAsBytes(fns.ownership), .store_modes = std.mem.sliceAsBytes(fns.store_modes), .native_modules = fns.native_modules, .native_exports = fns.native_exports }, .previous = if (prev != null) &prev_arg else null }) catch unreachable;

    @memcpy(&r.interface_digests[index], res.digest[0..32]);

    r.interface_changed[index] = res.changed;

    for (res.type_pairs) |p| r.local_to_global_type[p.old_id] = p.new_id;
    for (res.func_pairs) |p| r.local_to_global_func[p.old_id] = p.new_id;
}

pub fn recordReplay(r: anytype, state: *const State, prev: *const history.Retained, first: usize, end_pos: usize) void {
    if (!r.cutoff_enabled or end_pos <= first) return;
    for (r.boundaries[first].words[0]..r.boundaries[end_pos].words[0]) |t| r.local_to_global_type[t] = @intCast(t);
    for (r.boundaries[first].words[history.Checkpoint.function_slot]..r.boundaries[end_pos].words[history.Checkpoint.function_slot]) |f| r.local_to_global_func[f] = @intCast(f);
    for (state.graph.order[first..end_pos]) |idx| { r.interface_digests[idx] = prev.interface_digests[idx]; r.interface_changed[idx] = false; }
}
