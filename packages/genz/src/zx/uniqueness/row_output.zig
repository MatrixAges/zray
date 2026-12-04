const std = @import("std");
const zx = @import("zx");
const Level = @import("summaries.zig").Level;
const Memo = @import("memo.zig");

pub fn Target(comptime Input: type, comptime field: []const u8) type {
    const Field = @FieldType(Input, field);

    return std.meta.Child(if (@typeInfo(Field) == .optional) @typeInfo(Field).optional.child else Field);
}

pub const Result = struct {
    pub const entry = @import("generated_genz_exports").uniqueness_result_retain;
    pub const Input = std.meta.Child(@typeInfo(@TypeOf(entry)).@"fn".param_types[1].?);
    pub const Settlement = Target(Input, "settlement");
    pub const Marks = Target(Input, "marks");
    pub const Reads = Target(Input, "reads");

    pub fn settlement(value: anytype) Memo.Settled {
        return .{ .passed = zx.columns.view(@FieldType(Memo.Settled, "passed"), value.passed), .output = std.mem.bytesAsSlice(Level, value.levels) };
    }
};

pub const Retain = struct {
    const Error = std.mem.Allocator.Error;

    pub fn retain(comptime target: anytype, owner: std.mem.Allocator, source: anytype) Error!@typeInfo(@typeInfo(@TypeOf(if (@TypeOf(target) == type) target.executeValue else target)).@"fn".return_type.?).error_union.payload {
        const function = if (@TypeOf(target) == type) target.executeValue else target;
        const Parameter = @typeInfo(@TypeOf(function)).@"fn".param_types[1].?;
        const indirect = @typeInfo(Parameter) == .pointer and @typeInfo(Parameter).pointer.size == .one;
        const Input = if (indirect) std.meta.Child(Parameter) else Parameter;
        const input = if (Input == @TypeOf(source)) source else zx.columns.borrow(Input, &source);

        return function(owner, if (indirect) &input else input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => std.debug.panic("ownership record retention failed: {s}", .{@errorName(err)}),
        };
    }
};

pub const Growth = struct {
    pub const Rows = struct {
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
};
