/// What is known about one list slot of a value: a `headered` buffer came from a growth allocation and carries the
/// header an append consults to extend it in place at its frontier; a `unique` buffer is mutable and no other live
/// value sees it, so its elements may be written in place.
pub const Level = packed struct(u3) {
    headered: bool,
    unique: bool,
    deferred: bool = false,
    const generated = @import("genz_options").generated_analysis;

    pub const none: Level = if (generated) Tables.constant("None") else .{ .headered = false, .unique = false };
    pub const all: Level = if (generated) Tables.constant("All") else .{ .headered = true, .unique = true };
    pub const fresh: Level = if (generated) Tables.constant("Fresh") else .{ .headered = false, .unique = true };

    pub fn join(left: Level, right: Level) Level {
        if (generated) return Tables.join[left.index()][right.index()];

        const headered = left.headered or right.headered;

        return .{ .headered = headered, .unique = left.unique or right.unique, .deferred = !headered and (left.deferred or right.deferred) };
    }
    pub fn meet(left: Level, right: Level) Level {
        if (generated) return Tables.meet[left.index()][right.index()];

        const headered = left.headered and right.headered;

        return .{ .headered = headered, .unique = left.unique and right.unique, .deferred = !headered and (left.deferred or right.deferred or left.headered or right.headered) };
    }

    pub fn lacks(value: Level, want: Level) bool {
        if (generated) return Tables.lacks[value.index()][want.index()];

        return (want.headered and !value.headered and !value.deferred) or (want.unique and !value.unique);
    }

    pub fn materialized(value: Level, want: Level, linear: bool) Level {
        if (generated) return Tables.materialized[value.index()][@intFromBool(want.unique)][@intFromBool(linear)];
        if (want.unique) return .{ .headered = true, .unique = linear };

        return .{ .headered = value.headered, .unique = value.unique, .deferred = true };
    }
    pub fn written(value: Level) Level {
        if (generated) return Tables.written[value.index()];

        return if (value.unique) value else .{ .headered = value.headered, .unique = true };
    }
    fn index(value: Level) u3 {
        return @bitCast(value);
    }
    /// A summary level that background analyses may read while it is stored.
    pub fn load(value: *const Level) Level {
        return @bitCast(@as(u3, @truncate(@atomicLoad(u8, @as(*const u8, @ptrCast(value)), .monotonic))));
    }

    pub fn store(value: *Level, next: Level) void {
        @atomicStore(u8, @as(*u8, @ptrCast(value)), @as(u3, @bitCast(next)), .monotonic);
    }
};

const Tables = struct {
    const std = @import("std");
    const generated = @import("generated_uniqueness_level");
    const predicate = @import("generated_uniqueness_level_lacks");
    const Input = @typeInfo(@TypeOf(generated.executeValue)).@"fn".param_types[1].?;
    const Value = @FieldType(Input, "left");
    const states = 1 << @bitSizeOf(Level);
    pub const join = binary("Join");
    pub const meet = binary("Meet");
    pub const lacks = missing();
    pub const materialized = copies();
    pub const written = writes();

    pub fn constant(comptime operation: []const u8) Level {
        return evaluate(operation, @bitCast(@as(u3, 0)), @bitCast(@as(u3, 0)), false);
    }

    fn source(comptime T: type, value: Level) T {
        return .{ .headered = value.headered, .unique = value.unique, .deferred = value.deferred };
    }
    fn evaluate(comptime operation: []const u8, left: Level, right: Level, linear: bool) Level {
        var memory = std.heap.FixedBufferAllocator.init(&.{});
        const input = Input{ .operation = @field(@FieldType(Input, "operation"), operation), .left = source(Value, left), .right = source(Value, right), .linear = linear };
        const value = generated.executeValue(memory.allocator(), input) catch |err| @compileError(@errorName(err));

        return .{ .headered = value.headered, .unique = value.unique, .deferred = value.deferred };
    }
    fn binary(comptime operation: []const u8) [states][states]Level {
        @setEvalBranchQuota(1000000);

        var values: [states][states]Level = undefined;

        for (&values, 0..) |*row, left| for (row, 0..) |*value, right| {
            value.* = evaluate(operation, @bitCast(@as(u3, @intCast(left))), @bitCast(@as(u3, @intCast(right))), false);
        };

        return values;
    }

    fn missing() [states][states]bool {
        @setEvalBranchQuota(1000000);

        var values: [states][states]bool = undefined;

        for (&values, 0..) |*row, left| for (row, 0..) |*value, right| {
            const Raw = std.meta.Child(@FieldType(std.meta.Child(predicate.Input), "left"));
            const a = source(Raw, @bitCast(@as(u3, @intCast(left))));
            const b = source(Raw, @bitCast(@as(u3, @intCast(right))));
            var memory = std.heap.FixedBufferAllocator.init(&.{});
            value.* = predicate.executeIn(memory.allocator(), &.{ .left = &a, .right = &b }) catch |err| @compileError(@errorName(err));
        };

        return values;
    }

    fn copies() [states][2][2]Level {
        @setEvalBranchQuota(1000000);

        var values: [states][2][2]Level = undefined;

        for (&values, 0..) |*row, left| for (row, 0..) |*options, unique| for (options, 0..) |*value, linear| {
            value.* = evaluate("Materialized", @bitCast(@as(u3, @intCast(left))), .{ .headered = false, .unique = unique != 0 }, linear != 0);
        };

        return values;
    }

    fn writes() [states]Level {
        @setEvalBranchQuota(1000000);

        var values: [states]Level = undefined;

        for (&values, 0..) |*value, left| value.* = evaluate("Written", @bitCast(@as(u3, @intCast(left))), @bitCast(@as(u3, 0)), false);

        return values;
    }
};
