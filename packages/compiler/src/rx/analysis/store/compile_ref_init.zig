const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const AppState = @import("../app_state.zig");
const target = @import("../call/target.zig");
const Graph = @import("../project/source_graph/model.zig");
const Analyze = @import("ref_init_analyze.zig");
const Imports = @import("ref_init_imports.zig");
const synth_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxSynthRefModule", "rx_synth_ref_module");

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

        const aliases, const type_names = try Analyze.buildAliases(tmp, base_aliases, vt, col.names);
        const syn = synth_rule.executeCanonical(tmp, .{ .owned = true, .init_param = rf.init_param, .init_body = rf.init_body_source.?, .init_is_block = rf.init_is_block, .dispose_local = rf.dispose_local.?, .import_names = col.names, .type_names = type_names }) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;

        const init_imps = if (rf.init_param == null) col.imports else blk: {
            const cap_t = rf.init_param_type orelse Imports.findCapType(ctx.types, ctx.native_modules, @backingInt(vt)) orelse return .{ .path = doc.path, .location = rf.location, .code = "contract", .message = "createRef init capability parameter requires an explicit capability type annotation" };
            const out = try tmp.alloc(frontend.project.FunctionImport, col.imports.len + 1);

            @memcpy(out[0..col.imports.len], col.imports);

            out[col.imports.len] = .{ .name = "use__zx_ref_cap", .output_type = cap_t, .intrinsic = .capabilityHook };

            break :blk out;
        };

        switch (try Analyze.analyze(alloc, backing, doc.path, syn.init_source, aliases, init_imps, ctx, fns)) {
            .ir => |ir| rf.init_program = ir,
            .diag => |d| return d,
        }

        const disp_aliases = [_]zx.ir.Export{.{ .name = "__ZxRefValue", .type_id = vt }};
        const disp_imp = [_]frontend.project.FunctionImport{.{ .name = rf.dispose_local.?, .id = rf.dispose_fn_id.?, .input_type = vt, .output_type = frontend.types.scalarId(.void) }};

        switch (try Analyze.analyze(alloc, backing, doc.path, syn.dispose_source, &disp_aliases, &disp_imp, ctx, fns)) {
            .ir => |ir| rf.dispose_program = ir,
            .diag => |d| return d,
        }
    }

    return null;
}
