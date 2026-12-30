const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const AppState = @import("../app_state.zig");
const target = @import("../call/target.zig");
const Graph = @import("../project/source_graph/model.zig");
const Analyze = @import("ref_init_analyze.zig");
const Rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxRefInitImports", "rx_ref_init_imports");

pub fn compile(alloc: std.mem.Allocator, backing: std.mem.Allocator, doc: frontend.project.Source, edges: []const Graph.Edge, base_aliases: []const zx.ir.Export, refs: []AppState.StateRef, ctx: *frontend.Context, fns: zx.ir.FunctionTable) rx.HostError!?target.Diagnostic {
    if (refs.len == 0) return null;

    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const tmp = scratch.allocator();
    var values: std.ArrayList(u32) = .empty;

    for (refs) |rf| if (rf.owned and rf.init_body_source != null and rf.init_param != null and rf.init_param_type == null) try values.append(tmp, @backingInt(rf.value_type.?));

    var imports: std.ArrayList(frontend.project.FunctionImport) = .empty;
    const caps = try collectImports(tmp, doc.source, edges, ctx.native_modules, fns, ctx.types, values.items, &imports);
    var next_cap: usize = 0;

    for (refs) |*rf| {
        const vt = rf.value_type.?;

        if (!rf.owned) {
            rf.has_global_init = true;
            rf.init_arg_type = null;
            rf.init_program = try Analyze.borrowedProgram(alloc, doc.path, vt, ctx);

            continue;
        }

        switch (try Analyze.disposeProgram(alloc, doc.path, vt, rf.dispose_fn_id.?, ctx, fns)) {
            .ir => |ir| rf.dispose_program = ir,
            .diag => |d| return d,
        }

        const body_src = rf.init_body_source orelse {
            rf.has_global_init = false;
            rf.init_arg_type = null;
            rf.init_program = null;
            rf.scoped_init_program = null;

            continue;
        };

        if (rf.init_param) |p| {
            if (rf.init_param_type) |pt| {
                if (isCapabilityType(ctx.types, pt)) {
                    rf.has_global_init = true;
                    rf.init_arg_type = null;

                    switch (try Analyze.compileInit(alloc, backing, doc.path, body_src, rf.init_is_block, vt, .{ .name = p, .type_id = pt }, &.{}, base_aliases, imports.items, ctx, fns)) {
                        .ir => |ir| {
                            rf.init_program = ir;
                            rf.scoped_init_program = ir;
                        },
                        .diag => |d| return d,
                    }
                } else {
                    rf.has_global_init = false;
                    rf.init_arg_type = pt;
                    rf.init_program = null;

                    const arg_bindings = [_]frontend.expressions.Binding{.{ .name = p, .type_id = pt }};

                    switch (try Analyze.compileInit(alloc, backing, doc.path, body_src, rf.init_is_block, vt, null, &arg_bindings, base_aliases, imports.items, ctx, fns)) {
                        .ir => |ir| rf.scoped_init_program = ir,
                        .diag => |d| return d,
                    }
                }
            } else {
                const id = caps[next_cap] orelse return .{ .path = doc.path, .location = rf.location, .code = "contract", .message = "createRef init capability parameter requires an explicit capability type annotation" };
                next_cap += 1;

                const cap_t: zx.ir.TypeId = @fromBackingInt(id);
                rf.has_global_init = true;
                rf.init_arg_type = null;

                switch (try Analyze.compileInit(alloc, backing, doc.path, body_src, rf.init_is_block, vt, .{ .name = p, .type_id = cap_t }, &.{}, base_aliases, imports.items, ctx, fns)) {
                    .ir => |ir| {
                        rf.init_program = ir;
                        rf.scoped_init_program = ir;
                    },
                    .diag => |d| return d,
                }
            }
        } else {
            rf.has_global_init = true;
            rf.init_arg_type = null;

            switch (try Analyze.compileInit(alloc, backing, doc.path, body_src, rf.init_is_block, vt, null, &.{}, base_aliases, imports.items, ctx, fns)) {
                .ir => |ir| {
                    rf.init_program = ir;
                    rf.scoped_init_program = ir;
                },
                .diag => |d| return d,
            }
        }
    }

    return null;
}

fn isCapabilityType(types: zx.ir.TypeTable, tid: zx.ir.TypeId) bool {
    const idx = @backingInt(tid);

    if (idx >= types.kinds.len) return false;
    if (types.kinds[idx] != @backingInt(zx.ir.TypeTable.Rows.Kind.enumeration) or types.second[idx] != 1) return false;

    const first = types.first[idx];

    return first < types.names.len and std.mem.eql(u8, types.names[first], "__capability__");
}

pub fn collectImports(tmp: std.mem.Allocator, source: []const u8, edges: []const Graph.Edge, mods: zx.ir.NativeModuleTable, fns: zx.ir.FunctionTable, types: zx.ir.TypeTable, values: []const u32, imports: *std.ArrayList(frontend.project.FunctionImport)) rx.HostError![]const ?u32 {
    var rows: std.ArrayList(std.meta.Child(@FieldType(Rule.Input, "edges"))) = .empty;

    for (edges) |edge| if (edge.target == .native) try rows.append(tmp, .{ .offset = edge.location.offset, .native_specifier = edge.target.native });

    const members = try tmp.alloc(?[]const u8, fns.external.count());

    for (members, fns.external.members) |*out, path| out.* = if (path.len == 1) path[0] else null;

    const groups = if (values.len == 0) mods.type_ids[0..0] else mods.type_ids;
    const starts, const counts = .{ try tmp.alloc(u64, groups.len), try tmp.alloc(u64, groups.len) };
    var flat: std.ArrayList(u32) = .empty;

    for (groups, starts, counts) |ids, *start, *count| {
        start.* = flat.items.len;
        count.* = ids.len;

        try flat.appendSlice(tmp, ids);
    }

    const res = Rule.executeCanonical(tmp, .{
        .source = source, .edges = rows.items, .native_specifiers = mods.specifiers,
        .fn_externals = fns.externals, .fn_input_types = fns.input_types, .fn_output_types = fns.output_types,
        .ext_modules = fns.external.modules, .ext_exports = fns.external.exports, .ext_single_member = members,
        .cap_vt_indices = values, .native_type_ids_starts = starts, .native_type_ids_counts = counts, .native_type_ids_flat = flat.items,
        .type_kinds = types.kinds, .type_first = types.first, .type_second = types.second, .type_names = types.names, .enum_kind = @backingInt(zx.ir.TypeTable.Rows.Kind.enumeration),
    }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;

    for (res.imports) |row| try imports.append(tmp, .{
        .namespace = if (row.has_namespace) row.namespace else null, .name = row.name, .id = @fromBackingInt(row.fn_id),
        .input_type = @fromBackingInt(row.input_type), .output_type = @fromBackingInt(row.output_type),
    });

    return res.cap_type_ids;
}
