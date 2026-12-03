const std = @import("std");
const Analysis = @import("../../../analysis/analyze.zig");
const Record = @import("../../module_record.zig");
const Emitted = @import("emit.zig").Emitted;
const RemapIr = @import("remap_ir.zig");
const Iface = @import("remap_iface.zig");

pub fn run(b: anytype, alloc: std.mem.Allocator, analysis: *const Analysis.Result, rec: Record, emitted: Emitted) std.mem.Allocator.Error!@import("../type_builder.zig").Isolated {
    var next_res = analysis.*;
    var prog = analysis.value.ir;

    prog.types, prog.native_modules, prog.functions = .{ emitted.types, emitted.natives, emitted.functions };

    if (rec.body == .entry and rec.own_function == null) {
        prog.input_type = @fromBackingInt(b.types.map[@backingInt(prog.input_type)]);
        prog.output_type = @fromBackingInt(b.types.map[@backingInt(prog.output_type)]);
        prog.symbols = try RemapIr.remapSymbols(b, alloc, prog.symbols);
        prog.expressions = try RemapIr.remapExprs(b, alloc, prog.expressions);
        prog.contracts = try RemapIr.remapContracts(b, alloc, prog.contracts);
        prog.stores = try RemapIr.remapStores(b, alloc, prog.stores);
    } else {
        prog.input_type, prog.output_type = .{ @fromBackingInt(0), @fromBackingInt(0) };
        prog.symbols, prog.expressions, prog.contracts, prog.body = .{ .{}, .{}, .{}, .{} };
        prog.stores = if (rec.body == .entry) try RemapIr.remapStores(b, alloc, prog.stores) else .{};
    }

    next_res.value = .{ .ir = prog };
    next_res.nominal_types = emitted.origins;

    var next_rec = rec;

    next_rec.type_range = .{ .start = emitted.own_start, .end = emitted.own_end };
    next_rec.exports = try Iface.remapExports(b, alloc, rec.exports);
    next_rec.type_imports = try Iface.remapExports(b, alloc, rec.type_imports);
    next_rec.constant_exports = try Iface.remapConsts(b, alloc, rec.constant_exports);
    next_rec.constant_imports = try Iface.remapConsts(b, alloc, rec.constant_imports);
    next_rec.function_imports = try Iface.remapBindings(b, alloc, rec.function_imports);
    next_rec.reexports.functions = try Iface.remapBindings(b, alloc, rec.reexports.functions);

    if (rec.body == .function) next_rec.body = .{ .function = @fromBackingInt(b.funcs.map[@backingInt(rec.body.function)]) };
    if (rec.own_function) |id| next_rec.own_function = @fromBackingInt(b.funcs.map[@backingInt(id)]);

    return .{ .analysis = next_res, .record = next_rec };
}
