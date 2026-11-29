const std = @import("std");
const ir = @import("zx").ir;
const Self = @This();
const data = @import("nominal_data");
const generated = @import("parser_options").generated_parser;
pub const Origin = data.Origin;
pub const Item = data.Item;
pub const Table = data.Table;
pub const Storage = data.Storage;

allocator: std.mem.Allocator,
items: Storage = .{},
pub fn append(self: *Self, types: ir.TypeTable, first: usize, origin: Origin) std.mem.Allocator.Error!void {
    try @import("../analysis/semantic/produce.zig").append(self.allocator, &self.items, types, first, origin);
}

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
    const release = @import("generated_origin_materialization_release");
    const Input = std.meta.Child(materialization.Input);
    const State = std.meta.Child(@FieldType(materialization.zx_pending, "store_0"));
    const Error = std.mem.Allocator.Error;

    const StoreHost = struct {
        store_0: *State,
        allocator: std.mem.Allocator,
        owners: [][]const u8,
        members: [][]const u8,
        names: [][]const u8,
        completed: u64 = 0,
        owned_names: bool = false,
        pub fn commit(self: *StoreHost, pending: anytype) Error!void {
            const next = pending.store_0 orelse return;

            const target = switch (next.column) {
                .Owners => self.owners,
                .Members => self.members,
                .Names => self.names,
            };

            if (next.own) {
                var copied: usize = 0;

                errdefer for (target[0..copied]) |text| self.allocator.free(text);

                for (next.source, target) |text, *slot| {
                    slot.* = try self.allocator.dupe(u8, text);
                    copied += 1;
                }

                switch (next.column) {
                    .Owners, .Members => self.completed += 1,
                    .Names => self.owned_names = true,
                }
            } else {
                @memcpy(target, next.source);
            }
        }
    };
    /// A null labels slice preserves and owns the original names for library admission.
    pub fn append(allocator: std.mem.Allocator, target: *data.Storage, source: data.Table, labels: ?[]const []const u8, own_origins: bool) Error!void {
        const count = source.count();

        if (count == 0 and source.kinds.len == 0 and source.owners.len == 0 and
            source.members.len == 0 and source.names.len == 0) return;

        const name_count = if (labels == null) source.names.len else count;

        try target.ids.ensureUnusedCapacity(allocator, count);
        try target.kinds.ensureUnusedCapacity(allocator, source.kinds.len);
        try target.owners.ensureUnusedCapacity(allocator, source.owners.len);
        try target.members.ensureUnusedCapacity(allocator, source.members.len);
        try target.names.ensureUnusedCapacity(allocator, name_count);

        const origins = data.Table.borrow(std.meta.Child(@FieldType(Input, "source")), source);
        const state: std.meta.Child(State) = .{ .column = .Owners, .source = &.{}, .own = false };
        var state_ptr: State = &state;

        var host: StoreHost = .{
            .store_0 = &state_ptr,
            .allocator = allocator,
            .owners = target.owners.unusedCapacitySlice()[0..source.owners.len],
            .members = target.members.unusedCapacitySlice()[0..source.members.len],
            .names = target.names.unusedCapacitySlice()[0..name_count],
        };

        const input: Input = .{ .source = &origins, .names = source.names, .labels = labels, .own_origins = own_origins };
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        errdefer {
            var empty = std.heap.FixedBufferAllocator.init(&.{});
            const cleanup = release.executeValue(empty.allocator(), host.completed) catch unreachable;

            if (cleanup != .None) for (host.owners) |owner| allocator.free(owner);
            if (cleanup == .OwnersAndMembers) for (host.members) |member| allocator.free(member);
            if (host.owned_names) for (host.names) |name| allocator.free(name);
        }

        materialization.executeIn(scratch.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        target.ids.appendSliceAssumeCapacity(source.ids);
        target.kinds.appendSliceAssumeCapacity(source.kinds);

        _ = target.owners.addManyAsSliceAssumeCapacity(host.owners.len);
        _ = target.members.addManyAsSliceAssumeCapacity(host.members.len);
        _ = target.names.addManyAsSliceAssumeCapacity(host.names.len);
    }
};
