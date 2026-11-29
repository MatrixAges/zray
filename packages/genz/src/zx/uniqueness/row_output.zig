const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const memory = zx.memory;
const Level = @import("summaries.zig").Level;
const Memo = @import("memo.zig");
const Function = @import("function.zig");

pub const ContributionRows = struct {
    callees: memory.ReadColumn,
    levels: memory.ListColumn,
    pub fn init(values: []const Function.Contribution) ContributionRows {
        return .{
            .callees = memory.borrowReadColumn(u32, "callee", values),
            .levels = memory.borrowSliceColumn(&.{"levels"}, values),
        };
    }

    pub fn view(self: *const ContributionRows, comptime View: type) View {
        return .{ .callees = @ptrCast(&self.callees), .levels = @ptrCast(&self.levels), .count = self.callees.count };
    }
};

pub fn Target(comptime Input: type, comptime field: []const u8) type {
    const Field = @FieldType(Input, field);

    return std.meta.Child(if (@typeInfo(Field) == .optional) @typeInfo(Field).optional.child else Field);
}

pub fn settlement(owner: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!Memo.Settled {
    const passed = try owner.alloc(Function.Contribution, value.passed.len);
    var initialized: usize = 0;

    errdefer {
        for (passed[0..initialized]) |row| owner.free(row.levels);

        owner.free(passed);
    }

    for (passed, value.passed) |*row, source| {
        row.* = .{
            .callee = source.callee,
            .levels = try owner.dupe(Level, @ptrCast(source.guarantees)),
        };

        initialized += 1;
    }

    return .{ .passed = passed, .output = try owner.dupe(Level, @ptrCast(value.levels)) };
}

pub fn marks(owner: std.mem.Allocator, values: anytype) std.mem.Allocator.Error![]const Function.Mark {
    const result = try owner.alloc(Function.Mark, values.len);

    for (result, values) |*row, value| {
        row.* = .{
            .output = value.output,
            .function = value.function_index,
            .slot = value.slot,
            .want = @bitCast(@as(u3, @intCast(value.want))),
        };
    }

    return result;
}

pub fn reads(owner: std.mem.Allocator, values: anytype) std.mem.Allocator.Error![]const Function.Read {
    const result = try owner.alloc(Function.Read, values.len);

    for (result, values) |*row, value| {
        row.* = .{
            .table = @fromBackingInt(@intCast(value.table)),
            .function = value.function_index,
            .slot = value.slot,
            .value = @bitCast(@as(u3, @intCast(value.value))),
        };
    }

    return result;
}

pub fn growth(owner: std.mem.Allocator, snapshot: anytype) std.mem.Allocator.Error!Growth.Rows {
    const normalized = try growthRows(Growth.Normalized, owner, snapshot.normalized);

    errdefer owner.free(normalized);

    return .{
        .normalized = normalized,
        .renewed = try growthRows(Growth.Renewed, owner, snapshot.renewed),
    };
}

fn growthRows(comptime Row: type, owner: std.mem.Allocator, snapshot: anytype) std.mem.Allocator.Error![]const Row {
    if (snapshot.stored) |raw| return Retain.copyRows(Row, owner, raw);

    const rows = try owner.alloc(Row, snapshot.items.len);

    for (rows, snapshot.items) |*row, value| {
        const want: Level = @bitCast(@as(u3, @intCast(value.want)));

        row.* = if (Row == Growth.Normalized)
            .{ .id = @fromBackingInt(@as(u32, @intCast(value.key))), .want = want }

        else
            .{ .key = value.key, .want = want };
    }

    return rows;
}

pub const Retain = struct {
    const storage = zx.columns.storage;
    const Error = std.mem.Allocator.Error;

    pub fn plan(owner: std.mem.Allocator, source: *const Function.Plan) Error!Function.Plan {
        return (try @import("program/visits.zig").AdoptPlan.run(owner, source, null)).plan();
    }
    pub fn marks(owner: std.mem.Allocator, source: []const Function.Mark) Error![]const Function.Mark {
        const entry = @import("generated_uniqueness_retain_rows");
        const input = rowInput(std.meta.Child(entry.Input), source);
        const retained = try retain(entry, owner, input);

        return copyRows(Function.Mark, owner, retained);
    }

    pub fn rowInput(comptime Input: type, source: anytype) Input {
        return .{ .source = std.mem.sliceAsBytes(source), .count = source.len, .width = @sizeOf(std.meta.Elem(@TypeOf(source))) };
    }
    pub fn copyRows(comptime Row: type, owner: std.mem.Allocator, raw: []const u8) Error![]const Row {
        if (raw.len == 0) return &.{};

        const aligned: []align(@alignOf(Row)) const u8 = @alignCast(raw);

        return owner.dupe(Row, std.mem.bytesAsSlice(Row, aligned));
    }
    pub fn flow(owner: std.mem.Allocator, held: []const bool, text_held: []const bool, written: []const bool) Error!Memo.Flowed {
        const entry = @import("generated_uniqueness_retain_flow");
        const result = try retain(entry, owner, .{ .held = held, .text_held = text_held, .written = written });

        return .{ .held = result.held, .text_held = result.text_held, .written = result.written };
    }

    fn retain(comptime entry: type, owner: std.mem.Allocator, source: anytype) Error!@typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload {
        const Parameter = @typeInfo(@TypeOf(entry.executeValue)).@"fn".param_types[1].?;
        const indirect = @typeInfo(Parameter) == .pointer and @typeInfo(Parameter).pointer.size == .one;
        const Input = if (indirect) std.meta.Child(Parameter) else Parameter;
        const input = storage.view(Input, source);

        return entry.executeValue(owner, if (indirect) &input else input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => std.debug.panic("ownership record retention failed: {s}", .{@errorName(err)}),
        };
    }
};

pub const Growth = struct {
    const generated = @import("genz_options").generated_analysis;
    pub const Normalized = struct { id: ir.ExprId, want: Level };
    pub const Renewed = struct { key: u64, want: Level };

    pub const Rows = struct {
        normalized: []const Normalized = &.{},
        renewed: []const Renewed = &.{},
    };
    pub const Columns = struct {
        keys: zx.memory.ReadColumn,
        wants: zx.memory.ReadColumn,
        wide: bool,
        pub fn borrow(entries: anytype) Columns {
            const Item = std.meta.Elem(@TypeOf(entries));
            const wide = @hasField(Item, "key");
            const member = if (wide) "key" else "id";

            return .{
                .keys = zx.memory.borrowReadColumn(@FieldType(Item, member), member, entries),
                .wants = zx.memory.borrowReadColumn(Level, "want", entries),
                .wide = wide,
            };
        }
    };

    pub const Store = if (generated) Rows else Seed;

    pub fn init(allocator: std.mem.Allocator) Store {
        return if (generated) .{} else .{ .normalized = .init(allocator), .renewed = .init(allocator) };
    }

    pub fn clear(store: *Store) void {
        if (generated) {
            store.* = .{};
        } else {
            store.normalized.clearRetainingCapacity();
            store.renewed.clearRetainingCapacity();
        }
    }

    pub fn restore(store: *Store, rows: Rows) std.mem.Allocator.Error!void {
        if (generated) {
            store.* = rows;
        } else {
            clear(store);

            for (rows.normalized) |entry| try store.normalized.put(entry.id, entry.want);
            for (rows.renewed) |entry| try store.renewed.put(entry.key, entry.want);
        }
    }

    const Seed = struct {
        normalized: std.AutoHashMap(ir.ExprId, Level),
        renewed: std.AutoHashMap(u64, Level),
        pub fn clone(self: *const Seed, allocator: std.mem.Allocator) std.mem.Allocator.Error!Seed {
            var normalized = try self.normalized.cloneWithAllocator(allocator);

            errdefer normalized.deinit();

            return .{ .normalized = normalized, .renewed = try self.renewed.cloneWithAllocator(allocator) };
        }
        pub fn capture(self: *const Seed, allocator: std.mem.Allocator) std.mem.Allocator.Error!Rows {
            const normalized = try allocator.alloc(Normalized, self.normalized.count());

            errdefer allocator.free(normalized);

            const renewed = try allocator.alloc(Renewed, self.renewed.count());
            var copies = self.normalized.iterator();
            var renewals = self.renewed.iterator();

            for (normalized) |*target| {
                const entry = copies.next().?;

                target.* = .{ .id = entry.key_ptr.*, .want = entry.value_ptr.* };
            }

            for (renewed) |*target| {
                const entry = renewals.next().?;

                target.* = .{ .key = entry.key_ptr.*, .want = entry.value_ptr.* };
            }

            return .{ .normalized = normalized, .renewed = renewed };
        }
    };
};
