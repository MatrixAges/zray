const std = @import("std");
const ir = @import("zx").ir;

pub const Mapping = union(enum) {
    dense: []const ir.TypeId,
    sparse: []const ?ir.TypeId,
    pub fn at(self: Mapping, index: u32) ir.TypeId {
        return switch (self) {
            .dense => |values| values[index],
            .sparse => |values| values[index].?,
        };
    }
};

pub fn value(allocator: std.mem.Allocator, types: ir.TypeTable, index: usize, mapping: Mapping) std.mem.Allocator.Error!ir.TypeValue {
    const source = types.at(index);
    var scalar: [2]u32 = undefined;

    const target = switch (source) {
        .tuple => |children| try allocator.alloc(u32, children.len),
        .object => |fields| try allocator.alloc(u32, fields.len),
        .tagged_union => |tagged| try allocator.alloc(u32, tagged.variants.len),
        else => &scalar,
    };

    errdefer if (source == .tuple or source == .object or source == .tagged_union) allocator.free(target);
    remapIds(source, mapping, target);

    return borrowValue(source, target);
}

fn remapIds(source: ir.Type, mapping: Mapping, target: []u32) void {
    switch (source) {
        .optional, .list => |id| target[0] = @backingInt(mapping.at(@backingInt(id))),
        .task => |task| {
            target[0] = @backingInt(mapping.at(@backingInt(task.result)));
            target[1] = @backingInt(mapping.at(@backingInt(task.errors)));
        },
        .tuple => |children| for (target, 0..) |*item, index| {
            item.* = @backingInt(mapping.at(@backingInt(children.at(index))));
        },
        .object => |fields| for (fields.types, target) |id, *item| {
            item.* = @backingInt(mapping.at(id));
        },
        .tagged_union => |tagged| for (tagged.variants.types, target) |id, *item| {
            item.* = @backingInt(mapping.at(id));
        },
        .scalar, .enumeration, .error_set, .native_reference => {},
    }
}

fn borrowValue(source: ir.Type, target: []const u32) ir.TypeValue {
    return switch (source) {
        .scalar => |item| .{ .scalar = item },
        .enumeration => |item| .{ .enumeration = .{ .name = item.name, .members = item.members } },
        .error_set => |names| .{ .error_set = names },
        .native_reference => |name| .{ .native_reference = name },
        .optional => .{ .optional = @fromBackingInt(target[0]) },
        .list => .{ .list = @fromBackingInt(target[0]) },
        .task => .{ .task = .{ .result = @fromBackingInt(target[0]), .errors = @fromBackingInt(target[1]) } },
        .tuple => .{ .tuple = @as([*]const ir.TypeId, @ptrCast(target.ptr))[0..target.len] },
        .object => |fields| .{ .object = .{ .names = fields.names, .types = target, .len = fields.len } },
        .tagged_union => |tagged| .{ .tagged_union = .{ .name = tagged.name, .variants = .{ .names = tagged.variants.names, .types = target, .len = tagged.variants.len } } },
    };
}
