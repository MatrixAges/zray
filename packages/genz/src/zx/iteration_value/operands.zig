const std = @import("std");
const ir = @import("zx").ir;
const Context = @import("root.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const entry = @import("generated_lower_iteration_elements");
pub const Output = entry.Output;

pub fn lower(context: *Context, allocator: std.mem.Allocator, operands: []const ir.ExprId, fields: ?[]const u32, observe: bool) Lower.Error!Output {
    const lowering = context.lowering;

    const input: std.meta.Child(entry.Input) = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(lowering),
        .operands = @ptrCast(operands),
        .fields = fields,
        .observe = observe,
    };

    return entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
}
