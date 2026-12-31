const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const ir = zx.ir;
const root = @import("../root.zig");
const compiled = frontend.project.compiled;
const Binary = compiled.host_input.Binary;

pub fn mapErr(err: anytype) root.codec.Error {
    return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        else => error.InvalidLibrary,
    };
}

pub fn checkStatus(status: anytype) root.codec.Error!void {
    switch (status) {
        .Valid => {},
        .IncompatibleVersion => return error.IncompatibleLibraryVersion,
        .Invalid => return error.InvalidLibrary,
    }
}

pub fn build(arena: *std.heap.ArenaAllocator, out: anytype, build_entries: bool) root.codec.Error!root.Result {
    const owned = arena.allocator();
    const types, const nominal_types, const natives = .{ zx.columns.view(ir.TypeTable, out.table), zx.columns.view(@FieldType(root.Result, "nominal_types"), out.origins), zx.columns.view(ir.NativeModuleTable, out.natives) };
    var functions: ir.FunctionStorage = .{};

    for (out.functions) |f| try functions.append(owned, try Binary.function_descriptor(owned, f));

    const exports = try owned.alloc(compiled.Export, out.exports.len);

    for (out.exports, exports) |e, *slot| {
        const s = try Binary.surface.Owned.materialize(owned, e);
        slot.* = .{ .name = e.name, .path = e.path, .function = if (e.function) |id| @fromBackingInt(id) else null, .types = s.types, .constants = s.constants, .members = try frontend.project.FunctionImport.takePublished(owned, e.members) };
    }

    const initializers = try owned.alloc(compiled.StoreInitializer, out.initializers.len);

    for (out.initializers, initializers) |row, *slot| slot.* = .{ .identity = row.identity, .schema_version = row.schema_version, .function = @fromBackingInt(row.function) };

    const base = root.program(types, functions.view(), natives);

    return .{ .arena = arena.*, .program = base, .exports = exports, .entries = if (build_entries) try root.Result.buildEntries(owned, base, exports) else &.{}, .nominal_types = nominal_types, .store_initializers = initializers };
}
