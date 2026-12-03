const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Binding = @import("../../function_import.zig");

pub fn remapExports(b: anytype, alloc: std.mem.Allocator, src: []const ir.Export) std.mem.Allocator.Error![]const ir.Export {
    const out = try alloc.dupe(ir.Export, src);

    for (out) |*e| e.type_id = @fromBackingInt(b.types.map[@backingInt(e.type_id)]);

    return out;
}

pub fn remapConsts(b: anytype, alloc: std.mem.Allocator, src: []const ir.Constant) std.mem.Allocator.Error![]const ir.Constant {
    const out = try alloc.dupe(ir.Constant, src);

    for (out) |*c| c.type_id = @fromBackingInt(b.types.map[@backingInt(c.type_id)]);

    return out;
}

pub fn remapBindings(b: anytype, alloc: std.mem.Allocator, src: []const Binding) std.mem.Allocator.Error![]const Binding {
    const out = try alloc.dupe(Binding, src);

    for (out) |*f| {
        if (f.intrinsic == null) if (f.id) |id| { f.id = @fromBackingInt(b.funcs.map[@backingInt(id)]); };
        if (f.input_type) |t| f.input_type = @fromBackingInt(b.types.map[@backingInt(t)]);
        if (f.output_type) |t| f.output_type = @fromBackingInt(b.types.map[@backingInt(t)]);
    }

    return out;
}
