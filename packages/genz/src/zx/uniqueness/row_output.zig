const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Level = @import("summaries.zig").Level;
const Memo = @import("memo.zig");

pub fn Target(comptime Input: type, comptime field: []const u8) type {
    const Field = @FieldType(Input, field);

    return std.meta.Child(if (@typeInfo(Field) == .optional) @typeInfo(Field).optional.child else Field);
}

pub fn settlement(owner: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!Memo.Settled {
    const kept = try Retain.retain(@import("generated_uniqueness_result_retain"), owner, value);

    return .{ .passed = zx.columns.view(@FieldType(Memo.Settled, "passed"), kept.passed), .output = std.mem.bytesAsSlice(Level, kept.levels) };
}

pub fn retainColumns(owner: std.mem.Allocator, source: anytype) std.mem.Allocator.Error!@TypeOf(source) {
    var retained: @TypeOf(source) = .{};

    errdefer releaseColumns(owner, retained);

    inline for (@typeInfo(@TypeOf(source)).@"struct".field_names) |name| {
        const column = @field(source, name);

        @field(retained, name) = try owner.dupe(std.meta.Elem(@TypeOf(column)), column);
    }

    return retained;
}

pub fn releaseColumns(owner: std.mem.Allocator, source: anytype) void {
    inline for (@typeInfo(@TypeOf(source)).@"struct".field_names) |name| {
        owner.free(@field(source, name));
    }
}

pub const Retain = struct {
    const storage = zx.columns.storage;
    const Error = std.mem.Allocator.Error;

    pub fn retain(comptime entry: type, owner: std.mem.Allocator, source: anytype) Error!@typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload {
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

    pub const Rows = if (generated) struct {
        normalized: Columns(u32) = .{},
        renewed: Columns(u64) = .{},
        pub fn retain(self: Rows, owner: std.mem.Allocator, previous: Rows) std.mem.Allocator.Error!Rows {
            const shared = self.normalized.sameStorage(previous.normalized);
            const normalized = if (shared) self.normalized else try self.normalized.retain(owner);

            errdefer if (!shared) {
                owner.free(normalized.keys);
                owner.free(normalized.wants);
            };

            return .{
                .normalized = normalized,
                .renewed = if (self.renewed.sameStorage(previous.renewed)) self.renewed else try self.renewed.retain(owner),
            };
        }
    } else struct {
        normalized: []const Normalized = &.{},
        renewed: []const Renewed = &.{},
    };

    fn Columns(comptime Key: type) type {
        return struct {
            keys: []const Key = &.{},
            wants: []const u8 = &.{},
            fn sameStorage(self: @This(), previous: @This()) bool {
                return self.keys.ptr == previous.keys.ptr and self.wants.ptr == previous.wants.ptr and self.keys.len == previous.keys.len;
            }
            fn retain(self: @This(), owner: std.mem.Allocator) std.mem.Allocator.Error!@This() {
                const keys = try owner.dupe(Key, self.keys);

                errdefer owner.free(keys);

                return .{ .keys = keys, .wants = try owner.dupe(u8, self.wants) };
            }
        };
    }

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
