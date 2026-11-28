const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");

pub fn lower(self: *Lower, output: *std.ArrayList(node.Declaration)) Lower.Error!void {
    const plan = try LayoutPlan.create(self.allocator, self.program.types, self.program.input_type, self.program.output_type);

    for (plan.type_ids) |index| {
        const value = self.program.types.at(index);

        if (value == .task) continue;

        var fields: std.ArrayList(node.Field) = .empty;

        const kind: []const u8 = switch (value) {
            .scalar => |scalar| if (scalar == .string) "string" else "scalar",
            .enumeration, .error_set => "scalar",
            .optional => "optional",
            .list => "list",
            .object, .tuple => "object",
            .native_reference => "native_reference",
            .task => unreachable,
        };

        try fields.append(self.allocator, .{ .name = "kind", .value = try self.builder.expression(.{ .enum_literal = kind }) });

        switch (value) {
            .list, .optional => |child| try fields.append(self.allocator, .{ .name = "child", .value = try reference(self, plan.numbers, child) }),
            .object, .tuple => {
                var children: std.ArrayList(node.Field) = .empty;

                switch (value) {
                    .object => |items| for (0..items.len) |view_index| {
                        const field = items.at(view_index);

                        try children.append(self.allocator, .{ .name = field.name, .value = try reference(self, plan.numbers, field.type_id) });
                    },
                    .tuple => |items| for (0..items.len, 0..) |item_index, child_index| {
                        const child = items.at(item_index);

                        try children.append(self.allocator, .{ .name = try std.fmt.allocPrint(self.allocator, "{d}", .{child_index}), .value = try reference(self, plan.numbers, child) });
                    },
                    else => unreachable,
                }

                try fields.append(self.allocator, .{ .name = "fields", .value = try self.builder.expression(.{ .object = .{ .fields = try children.toOwnedSlice(self.allocator) } }) });
            },
            else => {},
        }

        try output.append(self.allocator, .{ .constant = .{
            .name = try std.fmt.allocPrint(self.allocator, "zx_shape_{d}", .{plan.numbers[index]}),
            .value = try self.builder.expression(.{ .object = .{ .fields = try fields.toOwnedSlice(self.allocator) } }),
        } });
    }

    try output.append(self.allocator, .{ .constant = .{ .name = "input_shape", .value = try reference(self, plan.numbers, self.program.input_type), .exported = true } });
    try output.append(self.allocator, .{ .constant = .{ .name = "output_shape", .value = try reference(self, plan.numbers, self.program.output_type), .exported = true } });
}

fn reference(self: *Lower, numbers: []const u32, id: ir.TypeId) Lower.Error!node.ExpressionId {
    return self.builder.identifier(try std.fmt.allocPrint(self.allocator, "zx_shape_{d}", .{numbers[@backingInt(id)]}));
}

pub const LayoutPlan = struct {
    pub const Plan = struct { type_ids: []const u32, numbers: []const u32 };

    pub fn create(allocator: std.mem.Allocator, types: ir.TypeTable, input: ir.TypeId, output: ir.TypeId) std.mem.Allocator.Error!Plan {
        const numbers = try allocator.alloc(u32, types.count());

        errdefer allocator.free(numbers);
        @memset(numbers, std.math.maxInt(u32));

        var order: std.ArrayList(u32) = .empty;

        errdefer order.deinit(allocator);

        const Frame = struct { node: u32, child: usize = 0 };
        var frames: std.ArrayList(Frame) = .empty;

        defer frames.deinit(allocator);

        for ([_]ir.TypeId{ input, output }) |root| {
            if (numbers[@backingInt(root)] != std.math.maxInt(u32)) continue;
            try frames.append(allocator, .{ .node = @backingInt(root) });

            while (frames.items.len != 0) {
                const top = &frames.items[frames.items.len - 1];
                const type_row = top.node;
                const value = types.at(type_row);

                const count: usize = switch (value) {
                    .optional, .list => 1,
                    .object => |fields| fields.len,
                    .tuple => |items| items.len,
                    else => 0,
                };

                if (top.child < count) {
                    const child = switch (value) {
                        .optional, .list => |child| child,
                        .object => |fields| fields.at(top.child).type_id,
                        .tuple => |items| items.at(top.child),
                        else => unreachable,
                    };

                    top.child += 1;

                    if (numbers[@backingInt(child)] == std.math.maxInt(u32)) try frames.append(allocator, .{ .node = @backingInt(child) });
                } else {
                    numbers[type_row] = @intCast(order.items.len);

                    try order.append(allocator, type_row);

                    frames.items.len -= 1;
                }
            }
        }

        return .{ .type_ids = try order.toOwnedSlice(allocator), .numbers = numbers };
    }
};
