const std = @import("std");
const Error = std.mem.Allocator.Error;

pub fn retain(allocator: std.mem.Allocator, order: anytype, result: anytype) Error!void {
    const fields_end = order.heads.len + order.fields.len;
    const words = try allocator.alloc(u64, fields_end + order.items.len);
    const heads = words[0..order.heads.len];
    const fields = words[order.heads.len..fields_end];
    const items = words[fields_end..];

    @memcpy(heads, order.heads);
    @memcpy(fields, order.fields);
    @memcpy(items, order.items);

    result.* = .{ .heads = heads, .fields = fields, .items = items };
}
