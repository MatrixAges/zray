const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Analysis = @import("../../../analysis/analyze.zig");
const Record = @import("../../module_record.zig");
const Tables = @import("emit_tables.zig");
const Fns = @import("emit_fns.zig");

pub const Emitted = struct {
    types: ir.TypeTable,
    origins: @import("../../nominal_origins.zig").Table,
    natives: ir.NativeModuleTable,
    functions: ir.FunctionTable,
    own_start: usize,
    own_end: usize,
};

pub fn run(b: anytype, alloc: std.mem.Allocator, analysis: *const Analysis.Result, rec: Record) std.mem.Allocator.Error!Emitted {
    const prog = &analysis.value.ir;
    const scalars = std.enums.values(ir.Scalar).len;
    var types: ir.TypeStorage = .{};

    for (0..scalars) |i| {
        b.types.map[i] = @intCast(i);

        try Fns.appendType(b, alloc, &types, prog.types, @intCast(i));
    }

    for (b.ext_types.items) |gid| {
        b.types.map[gid] = @intCast(types.count());

        try Fns.appendType(b, alloc, &types, prog.types, gid);
    }

    const own_start = types.count();

    for (rec.type_range.start..rec.type_range.end) |gid| {
        b.types.map[gid] = @intCast(types.count());

        try Fns.appendType(b, alloc, &types, prog.types, @intCast(gid));
    }

    const own_end = types.count();

    return .{
        .types = try types.finish(alloc),
        .origins = try Tables.emitOrigins(b, alloc, analysis.nominal_types, rec, scalars),
        .natives = try Tables.emitNatives(b, alloc, prog.native_modules),
        .functions = try Fns.emitFunctions(b, alloc, prog.functions, rec),
        .own_start = own_start,
        .own_end = own_end,
    };
}
