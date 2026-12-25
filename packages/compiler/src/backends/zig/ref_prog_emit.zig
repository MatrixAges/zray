const std = @import("std");
const zx = @import("zx");
const modules = @import("modules.zig");
const generating = @import("genz").zx.modules;
const references = @import("genz").zx.references;
const Cache = @import("cache.zig");

pub fn emit(owned: std.mem.Allocator, backing: std.mem.Allocator, scratch: std.mem.Allocator, prog: *const zx.ir.Program, app: *const zx.ir.Program, mod_name: []const u8, full_names: generating.Names, cache: ?*Cache, owned_ref: bool) modules.Error!struct { bool, bool, modules.File } {
    var view = prog.*;
    view.file_name, view.types, view.native_modules = .{ mod_name, app.types, app.native_modules };
    view.functions = if (owned_ref) app.functions else .{};

    if (!owned_ref) {
        const rendered = try modules.emitBackedWithDeps(owned, backing, view, .{ .types = full_names.types, .functions = &.{}, .shard_functions = full_names.shard_functions }, .entry, cache);

        return .{ false, false, .{ .name = mod_name, .source = rendered.source, .regular_calls = rendered.regular_calls, .imports = &.{} } };
    }

    const prep = try @import("genz").zx.prepareWithWorkspace(scratch, backing, view);
    var b = try modules.Batch.create(backing, prep, full_names, cache);

    defer b.deinit();

    const fl = b.analysis.value.entry_flags;
    const rendered = try b.emitWithDeps(owned, backing, .entry);
    const imports = try references.imports(owned, backing, view.expressions, view.contracts, full_names.functions, &.{});

    return .{ fl.io, fl.process, .{ .name = mod_name, .source = rendered.source, .regular_calls = rendered.regular_calls, .imports = imports } };
}
