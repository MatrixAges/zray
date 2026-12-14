const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const AppState = @import("../app_state.zig");
const target = @import("../call/target.zig");
const Graph = @import("../project/source_graph/model.zig");
const Analyze = @import("ref_init_analyze.zig");
const Imports = @import("ref_init_imports.zig");

pub fn compile(alloc: std.mem.Allocator, backing: std.mem.Allocator, doc: frontend.project.Source, edges: []const Graph.Edge, base_aliases: []const zx.ir.Export, refs: []AppState.StateRef, ctx: *frontend.Context, fns: zx.ir.FunctionTable) rx.HostError!?target.Diagnostic {
    if (refs.len == 0) return null;

    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const tmp = scratch.allocator();
    const col = try Imports.collect(tmp, doc, edges, ctx.native_modules, fns);

    for (refs) |*rf| {
        const vt = rf.value_type.?;

        if (!rf.owned) {
            rf.init_program = try Analyze.borrowedProgram(alloc, doc.path, vt, ctx);

            continue;
        }

        const cap_binding: ?frontend.expressions.Binding = if (rf.init_param) |p| blk: {
            const cap_t = rf.init_param_type orelse Imports.findCapType(ctx.types, ctx.native_modules, @backingInt(vt)) orelse return .{ .path = doc.path, .location = rf.location, .code = "contract", .message = "createRef init capability parameter requires an explicit capability type annotation" };

            break :blk .{ .name = p, .type_id = cap_t };
        } else null;

        switch (try Analyze.compileInit(alloc, backing, doc.path, rf.init_body_source.?, rf.init_is_block, vt, cap_binding, base_aliases, col.imports, ctx, fns)) {
            .ir => |ir| rf.init_program = ir,
            .diag => |d| return d,
        }

        switch (try Analyze.disposeProgram(alloc, doc.path, vt, rf.dispose_fn_id.?, ctx, fns)) {
            .ir => |ir| rf.dispose_program = ir,
            .diag => |d| return d,
        }
    }

    return null;
}
