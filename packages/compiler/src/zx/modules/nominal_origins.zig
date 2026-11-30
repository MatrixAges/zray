const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Self = @This();
const data = @import("nominal_data");
const generated = @import("parser_options").generated_parser;
pub const Origin = data.Origin;
pub const Item = data.Item;
pub const Table = data.Table;
pub const Storage = data.Storage;

allocator: std.mem.Allocator,
items: Storage = .{},
pub fn same(left: Origin, right: Origin) bool {
    if (std.meta.activeTag(left) != std.meta.activeTag(right)) return false;

    return switch (left) {
        .source => |path| std.mem.eql(u8, path, right.source),
        .native => |name| std.mem.eql(u8, name, right.native),
        .external => |entry| std.mem.eql(u8, entry.module, right.external.module) and std.mem.eql(u8, entry.member, right.external.member),
    };
}

pub fn seed(self: *Self, types: ir.TypeTable, values: Table) (std.mem.Allocator.Error || error{InvalidNominalTypes})!void {
    if (!try valid(types, values)) return error.InvalidNominalTypes;

    try self.copyValidated(types, values);
}

pub fn valid(types: ir.TypeTable, values: Table) std.mem.Allocator.Error!bool {
    if (!@import("parser_options").generated_parser) return @import("../analysis/semantic/seed_origins.zig").valid(types, values);

    const rule = @import("generated_origin_validation");
    const Input = std.meta.Child(rule.Input);
    const TypeColumns = std.meta.Child(@FieldType(Input, "table"));
    const Bindings = @typeInfo(@FieldType(Input, "origins")).pointer.child;
    const table = ir.TypeTable.borrow(TypeColumns, types);
    const bindings = Table.borrow(Bindings, values);
    const input: Input = .{ .table = &table, .origins = &bindings, .names = values.names };
    var fixed = std.heap.FixedBufferAllocator.init(&.{});
    var arena = std.heap.ArenaAllocator.init(fixed.allocator());

    defer arena.deinit();

    return rule.execute(&arena, &input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
}

/// Seeds from a trusted shared table that outlives this one, borrowing its origin strings.
pub fn borrow(self: *Self, types: ir.TypeTable, values: Table) std.mem.Allocator.Error!void {
    if (comptime generated) return @import("nominal_origins.zig").Materialize.append(self.allocator, &self.items, values, types.labels, false);

    for (0..values.count()) |index| {
        const item = values.at(index);

        try self.items.append(self.allocator, .{ .type_id = item.type_id, .origin = item.origin, .name = types.at(@backingInt(item.type_id)).nominalName().? });
    }
}

pub fn copyValidated(self: *Self, types: ir.TypeTable, values: Table) std.mem.Allocator.Error!void {
    if (comptime generated) return @import("nominal_origins.zig").Materialize.append(self.allocator, &self.items, values, types.labels, true);

    for (0..values.count()) |index| {
        const item = values.at(index);

        try self.items.append(self.allocator, .{
            .type_id = item.type_id,
            .origin = try data.copy(self.allocator, item.origin),
            .name = types.at(@backingInt(item.type_id)).nominalName().?,
        });
    }
}

pub fn copy(allocator: std.mem.Allocator, values: Table) std.mem.Allocator.Error!Self {
    var result: Self = .{ .allocator = allocator };

    errdefer inline for (@typeInfo(Storage).@"struct".field_names) |name| {
        @field(result.items, name).deinit(allocator);
    };

    try @import("nominal_origins.zig").Materialize.append(allocator, &result.items, values, null, true);

    return result;
}

pub const Materialize = struct {
    const materialization = @import("generated_origin_materialization");
    const Input = std.meta.Child(materialization.Input);
    const Error = std.mem.Allocator.Error;

    /// A null labels slice preserves and owns the original names for library admission.
    pub fn append(allocator: std.mem.Allocator, target: *data.Storage, source: data.Table, labels: ?[]const []const u8, own_origins: bool) Error!void {
        const count = source.count();

        if (count == 0 and source.kinds.len == 0 and source.owners.len == 0 and
            source.members.len == 0 and source.names.len == 0) return;

        const input: Input = .{ .ids = source.ids, .names = source.names, .labels = labels };
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const plan = zx.columns.invoke(materialization.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        try target.ids.ensureUnusedCapacity(allocator, count);
        try target.kinds.ensureUnusedCapacity(allocator, source.kinds.len);
        try target.owners.ensureUnusedCapacity(allocator, source.owners.len);
        try target.members.ensureUnusedCapacity(allocator, source.members.len);
        try target.names.ensureUnusedCapacity(allocator, plan.names.len);

        const owners = try copyColumn(allocator, &target.owners, source.owners, own_origins);

        errdefer if (own_origins) for (owners) |owner| allocator.free(owner);

        const members = try copyColumn(allocator, &target.members, source.members, own_origins);

        errdefer if (own_origins) for (members) |member| allocator.free(member);

        _ = try copyColumn(allocator, &target.names, plan.names, plan.own_names);

        target.ids.appendSliceAssumeCapacity(source.ids);
        target.kinds.appendSliceAssumeCapacity(source.kinds);

        target.owners.items.len += owners.len;
        target.members.items.len += members.len;
        target.names.items.len += plan.names.len;
    }

    fn copyColumn(allocator: std.mem.Allocator, target: *std.ArrayList([]const u8), source: []const []const u8, owned: bool) Error![][]const u8 {
        const pending = target.unusedCapacitySlice()[0..source.len];

        if (owned) {
            for (pending, source, 0..) |*slot, text, index| {
                errdefer for (pending[0..index]) |value| allocator.free(value);

                slot.* = try allocator.dupe(u8, text);
            }
        } else @memcpy(pending, source);

        return pending;
    }
};
