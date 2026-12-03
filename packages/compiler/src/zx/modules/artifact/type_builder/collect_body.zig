const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Record = @import("../../module_record.zig");
const Collect = @import("collect.zig");

pub fn markBody(b: anytype, alloc: std.mem.Allocator, prog: *const ir.Program, rec: Record, syms: ir.SymbolTable, exprs: ir.ExpressionTable, ctrs: ir.ContractTable, stores: []const u32) std.mem.Allocator.Error!bool {
    for (syms.types) |t| if (!try Collect.markType(b, alloc, prog.types, rec, t)) return false;
    for (exprs.types) |t| if (!try Collect.markType(b, alloc, prog.types, rec, t)) return false;

    for (0..exprs.count()) |i| if (exprs.callee(i)) |callee| {
        if (!try markFn(b, alloc, prog, rec, @backingInt(callee))) return false;
    };

    for (stores) |t| if (!try Collect.markType(b, alloc, prog.types, rec, t)) return false;
    for (ctrs.symbols, ctrs.expressions) |cs, ce| if (!try markBody(b, alloc, prog, rec, cs.*, ce.*, .{}, &.{})) return false;

    return true;
}

pub fn markFn(b: anytype, alloc: std.mem.Allocator, prog: *const ir.Program, rec: Record, id: u32) std.mem.Allocator.Error!bool {
    if (id >= prog.functions.count()) return false;
    if (b.funcs.epoch[id] == b.stamp) return true;

    b.funcs.epoch[id] = b.stamp;

    try b.fns.append(alloc, id);
    if (!try Collect.markType(b, alloc, prog.types, rec, prog.functions.input_types[id])) return false;
    if (!try Collect.markType(b, alloc, prog.types, rec, prog.functions.output_types[id])) return false;
    if (prog.functions.native_modules[id]) |nid| return markNative(b, alloc, prog, rec, nid);

    return true;
}

pub fn markNative(b: anytype, alloc: std.mem.Allocator, prog: *const ir.Program, rec: Record, id: u32) std.mem.Allocator.Error!bool {
    if (id >= prog.native_modules.count()) return false;
    if (b.natives.epoch[id] == b.stamp) return true;

    b.natives.epoch[id] = b.stamp;

    try b.nat_list.append(alloc, id);
    for (prog.native_modules.type_ids[id]) |t| if (!try Collect.markType(b, alloc, prog.types, rec, t)) return false;

    return true;
}
