const std = @import("std");
const ir = @import("zx").ir;
const Self = @This();
/// Numbers the list positions of every type depth first, so a sub-value at a path covers a contiguous slot range.
pub const Range = struct { lo: u32, hi: u32 };

types: ir.TypeTable,
counts: []const u32,
offsets: []const []const u32,
members: []const []const ir.TypeId,
unwrapped: []const ir.TypeId,
pub const Built = struct { slots: Self, texts: []const bool };

pub fn init(allocator: std.mem.Allocator, types: ir.TypeTable) std.mem.Allocator.Error!Built {
    if (@import("genz_options").generated_analysis) return buildGenerated(allocator, types);

    return seed(allocator, types);
}

fn seed(allocator: std.mem.Allocator, types: ir.TypeTable) std.mem.Allocator.Error!Built {
    const counts = try allocator.alloc(u32, types.count());
    const offsets = try allocator.alloc([]const u32, types.count());
    const members = try allocator.alloc([]const ir.TypeId, types.count());
    const unwrapped = try allocator.alloc(ir.TypeId, types.count());
    const known = try allocator.alloc(bool, types.count());
    const texts = try allocator.alloc(bool, types.count());

    @memset(known, false);

    for (0..types.count()) |index| _ = measure(types, counts, texts, known, @fromBackingInt(@intCast(index)));

    for (offsets, members, unwrapped, 0..) |*target, *member_types, *bare, index| {
        const len = switch (types.get(@fromBackingInt(@intCast(index)))) {
            .object => |fields| fields.len,
            .tuple => |items| items.len,
            else => 0,
        };

        const values = try allocator.alloc(u32, len);
        const member_values = try allocator.alloc(ir.TypeId, len);
        var total: u32 = 0;

        for (values, member_values, 0..) |*value, *member_type, step| {
            member_type.* = memberType(types, @fromBackingInt(@intCast(index)), @intCast(step));
            value.* = total;
            total += counts[@backingInt(member_type.*)];
        }

        var current: ir.TypeId = @fromBackingInt(@intCast(index));

        while (types.get(current) == .optional) current = types.get(current).optional;

        target.* = values;
        member_types.* = member_values;
        bare.* = current;
    }

    return .{ .slots = .{ .types = types, .counts = counts, .offsets = offsets, .members = members, .unwrapped = unwrapped }, .texts = texts };
}

fn measure(types: ir.TypeTable, counts: []u32, texts: []bool, known: []bool, type_id: ir.TypeId) u32 {
    const index = @backingInt(type_id);

    if (known[index]) return counts[index];

    texts[index] = false;

    const result: u32 = switch (types.get(type_id)) {
        .scalar => |value| scalar: {
            texts[index] = value == .string;

            break :scalar 0;
        },
        .list, .optional => |child| branch: {
            const child_count = measure(types, counts, texts, known, child);

            texts[index] = texts[@backingInt(child)];

            break :branch if (types.get(type_id) == .list) 1 else child_count;
        },
        .task => |task| future: {
            _ = measure(types, counts, texts, known, task.result);
            texts[index] = texts[@backingInt(task.result)];

            break :future 0;
        },
        .object => |fields| sum: {
            var total: u32 = 0;

            for (0..fields.len) |field| {
                const child = fields.at(field).type_id;
                total += measure(types, counts, texts, known, child);
                texts[index] = texts[index] or texts[@backingInt(child)];
            }

            break :sum total;
        },
        .tuple => |items| sum: {
            var total: u32 = 0;

            for (0..items.len) |item| {
                const child = items.at(item);

                total += measure(types, counts, texts, known, child);
                texts[index] = texts[index] or texts[@backingInt(child)];
            }

            break :sum total;
        },
        else => 0,
    };

    counts[index] = result;
    known[index] = true;

    return result;
}

fn memberType(types: ir.TypeTable, type_id: ir.TypeId, step: u32) ir.TypeId {
    return switch (types.get(type_id)) {
        .object => |fields| fields.at(step).type_id,
        .tuple => |items| items.at(step),
        else => unreachable,
    };
}

pub fn count(self: *const Self, type_id: ir.TypeId) u32 {
    return self.counts[@backingInt(type_id)];
}

/// Slot range and type of the member `step` of a value; optionals are transparent.
pub fn member(self: *const Self, type_id: ir.TypeId, step: u32) struct { offset: u32, type_id: ir.TypeId } {
    const owner = self.unwrap(type_id);

    return .{ .offset = self.offsets[@backingInt(owner)][step], .type_id = self.members[@backingInt(owner)][step] };
}

/// The member of an object or tuple whose slot range holds `slot`: the last one starting at or before it.
fn locate(self: *const Self, owner: ir.TypeId, slot: u32) u32 {
    const starts = self.offsets[@backingInt(owner)];
    var low: usize = 0;
    var high: usize = starts.len;

    while (high - low > 1) {
        const middle = low + (high - low) / 2;

        if (starts[middle] <= slot) low = middle else high = middle;
    }

    return @intCast(low);
}

pub fn unwrap(self: *const Self, type_id: ir.TypeId) ir.TypeId {
    return self.unwrapped[@backingInt(type_id)];
}

/// The list type stored at slot `slot` of a value of `type_id`.
pub fn listType(self: *const Self, type_id: ir.TypeId, slot: u32) ir.TypeId {
    if (@import("genz_options").generated_analysis) return generatedListType(self, type_id, slot);

    var current = self.unwrap(type_id);
    var remaining = slot;

    while (self.types.get(current) != .list) {
        const selected = self.member(current, self.locate(current, remaining));

        remaining -= selected.offset;
        current = self.unwrap(selected.type_id);
    }

    return current;
}

/// Member indices leading from a value of `type_id` to slot `slot`.
pub fn path(self: *const Self, allocator: std.mem.Allocator, type_id: ir.TypeId, slot: u32) std.mem.Allocator.Error![]const u32 {
    if (@import("genz_options").generated_analysis) return generatedPath(allocator, self, type_id, slot);

    var steps: std.ArrayList(u32) = .empty;
    var current = self.unwrap(type_id);
    var remaining = slot;

    while (self.types.get(current) != .list) {
        const step = self.locate(current, remaining);
        const selected = self.member(current, step);

        try steps.append(allocator, step);

        remaining -= selected.offset;
        current = self.unwrap(selected.type_id);
    }

    return steps.toOwnedSlice(allocator);
}

fn buildGenerated(allocator: std.mem.Allocator, types: ir.TypeTable) std.mem.Allocator.Error!Built {
    const generated = @import("generated_uniqueness_slots");
    const Input = std.meta.Child(generated.Input);

    const input = Input{
        .kinds = types.kinds,
        .first = types.first,
        .second = types.second,
        .children = types.children,
        .field_types = types.field_types,
    };

    const output = @import("zx").columns.invoke(generated.executeValue, allocator, &input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return .{ .slots = bindGenerated(types, output), .texts = output.texts };
}

pub fn bindGenerated(types: ir.TypeTable, output: anytype) Self {
    comptime std.debug.assert(@typeInfo(ir.TypeId).@"enum".tag_type == u32);

    return .{
        .types = types,
        .counts = output.counts,
        .offsets = output.offsets,
        .members = @ptrCast(output.members),
        .unwrapped = @ptrCast(output.unwrapped),
    };
}

fn generatedListType(slots: *const Self, type_id: ir.TypeId, slot: u32) ir.TypeId {
    const generated = @import("generated_uniqueness_list_type");
    const Input = std.meta.Child(generated.Input);
    const Layout = std.meta.Child(@FieldType(Input, "layout"));
    const layout = Layout{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) };
    var memory = std.heap.FixedBufferAllocator.init(&.{});
    const value = generated.executeIn(memory.allocator(), &.{ .layout = &layout, .kinds = slots.types.kinds, .type_id = @backingInt(type_id), .slot = slot }) catch |err| std.debug.panic("allocation-free slot query failed: {s}", .{@errorName(err)});

    return @fromBackingInt(value);
}

fn generatedPath(allocator: std.mem.Allocator, slots: *const Self, type_id: ir.TypeId, slot: u32) std.mem.Allocator.Error![]const u32 {
    const generated = @import("generated_uniqueness_slot_path");
    const Input = std.meta.Child(generated.Input);
    const Layout = std.meta.Child(@FieldType(Input, "layout"));
    const layout = Layout{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) };

    return generated.executeIn(allocator, &.{ .layout = &layout, .kinds = slots.types.kinds, .type_id = @backingInt(type_id), .slot = slot }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
}
