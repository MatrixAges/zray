const std = @import("std");
const dsl = @import("dsl");
const structure = @import("../../../schema.zig").builders;
const checks = @import("../../../checks.zig");
const Object = @import("Object.zig").Object;
const Type = @import("../../../labels/Type.zig").Type;
const tree = @import("../../../schema/tree/adapter.zig");

pub const Groups = struct {
    first: usize,
    starts: []const u32,
    next: []const ?u32,
    offsets: ?[]const u64 = null,
    pub fn singleton(first: usize) Groups {
        return .{ .first = first, .starts = &.{0}, .next = &.{null} };
    }
};

const StoreBase = structure.element("Store", struct {
    name: []const u8,
    version: u32,
}, structure.list(structure.choice(.{ .type = Type, .object = Object }), .{ .min = 1 }));

pub const Store = dsl.refineAlloc(StoreBase, checkStore);

fn checkStore(allocator: std.mem.Allocator, data: StoreBase.Data, input: anytype, context: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const node = dsl.ast.view(input);
    const generated = @import("rx_options").generated_rules;

    try checks.validate(.Common, data.attributes, node, reporter);

    if (comptime generated and tree.supports(@TypeOf(node))) {
        const groups = try validateGroups(allocator, data.children, node, reporter);

        if (comptime @TypeOf(context) == *?Groups) context.* = groups;

        return;
    }

    const seed = @import("../schema/seed.zig");

    try seed.check(data.children, node, reporter);

    if (comptime generated and @TypeOf(context) == *?Groups) context.* = try seed.group(allocator, node);
}

fn validateGroups(allocator: std.mem.Allocator, children: anytype, node: anytype, reporter: *dsl.Reporter) dsl.Error!Groups {
    if (children.len == 1 and children[0] == .object) return .singleton(0);
    if (children.len > std.math.maxInt(u32)) return error.OutOfMemory;

    var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var arena = std.heap.ArenaAllocator.init(scratch.allocator());

    defer arena.deinit();

    const temporary = arena.allocator();
    const rule = @import("generated_rx_store_schema");
    var input: std.meta.Child(rule.Input) = undefined;
    const result = try tree.invoke(rule, temporary, node, &input);

    if (result.diagnostic) |issue| {
        if (issue.where) |cursor| return checks.fail(tree.at(node, cursor), issue.attribute, issue.message, reporter);

        return checks.fail(node, issue.attribute, issue.message, reporter);
    }

    const first: usize = @intCast(result.first);

    if (result.singleton) return .singleton(first);

    return .{
        .first = first,
        .starts = try allocator.dupe(u32, result.starts),
        .next = try allocator.dupe(?u32, result.next),
        .offsets = try allocator.dupe(u64, result.offsets),
    };
}
