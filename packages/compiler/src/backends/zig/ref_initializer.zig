const std = @import("std");
const zx = @import("zx");
const modules = @import("modules.zig");
const library = @import("library.zig");
const emit_prog = @import("ref_prog_emit.zig");
const support = @import("ref_fn_support.zig");
const Cache = @import("cache.zig");

pub fn hasRefs(sources: anytype) bool {
    for (sources) |s| if (s.ref_kind != 0) return true;

    return false;
}

pub fn publishAll(bundle: *modules.Bundle, owned: std.mem.Allocator, backing: std.mem.Allocator, analysis: *const @import("frontend").AnalysisResult, sources: anytype, expected: []const []const u8, cache: ?*Cache) modules.Error!void {
    const app = &analysis.value.ir;
    var prep_arena = std.heap.ArenaAllocator.init(backing);

    defer prep_arena.deinit();

    var batch = try support.createBatch(owned, backing, prep_arena.allocator(), app, analysis.nominal_types, cache);

    defer batch.deinit();

    var out: std.ArrayList(modules.File), var roots: std.ArrayList(*const zx.ir.Program) = .{ .empty, .empty };
    const entries = try owned.alloc(modules.StoreInitializer, sources.len);

    try out.ensureTotalCapacity(owned, bundle.modules.len + sources.len);

    out.appendSliceAssumeCapacity(bundle.modules);

    for (sources, entries) |src, *entry| {
        if (src.ref_kind == 0) {
            const pub_init = try library.InitializerPublication.emit(owned, backing, src.identity, src.schema_version, src.program, .{ .types = expected, .functions = &.{} }, cache);

            try out.append(owned, pub_init.file);

            entry.* = pub_init.entry;

            continue;
        }

        const id = try library.InitializerPublication.Identity.create(owned, .Store, src.identity);
        const exec_init = src.ref_kind == 1 or src.ref_kind == 3;
        const io, const proc, const file = try emit_prog.emit(owned, backing, prep_arena.allocator(), src.program, app, id.module, batch.names, cache, exec_init);

        try out.append(owned, file);
        if (exec_init) try roots.append(prep_arena.allocator(), src.program);

        var disp_mod: []const u8 = "";

        if (src.ref_kind == 1) if (src.dispose_program) |dp| {
            const did = try library.InitializerPublication.Identity.create(owned, .Store, try std.fmt.allocPrint(prep_arena.allocator(), "$dispose:{s}", .{src.identity}));
            _, _, const dfile = try emit_prog.emit(owned, backing, prep_arena.allocator(), dp, app, did.module, batch.names, cache, true);

            disp_mod = did.module;

            try out.append(owned, dfile);
            try roots.append(prep_arena.allocator(), dp);
        };

        entry.* = .{ .identity = id.identity, .schema_version = src.schema_version, .module_name = id.module, .type_name = expected[@backingInt(src.program.output_type)], .ref_kind = src.ref_kind, .ref_sync = src.ref_sync, .ref_name = try owned.dupe(u8, src.ref_name), .dispose_module = disp_mod, .init_io = if (src.ref_kind == 1) io else false, .init_process = if (src.ref_kind == 1) proc else false };
    }

    const initializers = out.items[bundle.modules.len..];
    const calls = try prep_arena.allocator().alloc([]const []const u8, initializers.len);

    for (initializers, calls) |file, *slot| slot.* = file.regular_calls;
    try support.appendMissingFns(owned, backing, &batch, roots.items, calls, &out);

    bundle.modules, bundle.store_initializers = .{ out.items, entries };

    try reemitPrunedTypes(bundle, prep_arena.allocator(), &batch, analysis, sources);
}

pub fn reemitPrunedTypes(bundle: *modules.Bundle, scratch: std.mem.Allocator, batch: *const modules.Batch, analysis: *const @import("frontend").AnalysisResult, sources: anytype) modules.Error!void {
    const app = &batch.program;
    var all_roots: std.ArrayList(*const zx.ir.Program) = .empty;
    var types: std.ArrayList(u32) = .empty;

    try all_roots.append(scratch, app);
    try types.appendSlice(scratch, app.stores.types);

    for (sources) |src| {
        try all_roots.append(scratch, src.program);
        if (src.dispose_program) |dispose| try all_roots.append(scratch, dispose);
    }

    for (all_roots.items[1..]) |root| {
        try types.appendSlice(scratch, &.{ @backingInt(root.input_type), @backingInt(root.output_type) });
        try types.appendSlice(scratch, root.symbols.types);
        try types.appendSlice(scratch, root.expressions.types);
        try types.appendSlice(scratch, root.stores.types);
        for (root.contracts.symbols) |symbols| try types.appendSlice(scratch, symbols.types);
        for (root.contracts.expressions) |exprs| try types.appendSlice(scratch, exprs.types);
    }

    const init_fns = try modules.initializerFunctions(scratch, analysis);
    const graph = try @import("genz").zx.references.plan(scratch, batch.backing, app.functions, all_roots.items, init_fns);
    var view = batch.*;

    // Only the type renderer consumes this extended root column.
    view.program.stores.types = types.items;
    view.reachable_functions = graph.needed;
    view.prune_unreachable_types = true;
    view.compact = bundle.compact;
    const owned = bundle.arena.allocator();
    const rendered = try view.generateRendered(owned, batch.backing, .types);

    owned.free(bundle.types);

    bundle.types = rendered.takeSource(owned);
}
