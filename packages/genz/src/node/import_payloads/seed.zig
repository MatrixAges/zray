const std = @import("std");
const payloads = @import("../import_payloads.zig");
const view = @import("../view.zig");
const transfer = @import("zx").memory.column_transfer;

pub fn append(allocator: std.mem.Allocator, target: anytype, tags: anytype, offsets: []const u32, counts: []const u32, groups: transfer.Groups, comptime selected: bool) std.mem.Allocator.Error!void {
    const names = @typeInfo(@TypeOf(target.payloads)).@"struct".field_names;
    var bases: [names.len]u32 = undefined;

    inline for (names, counts, &bases) |name, count, *base| {
        if (count != 0) base.* = @intCast(@field(target.payloads, name).count());
    }

    if (selected) {
        for (tags, offsets) |tag, source| {
            const group = @backingInt(tag);

            if (!transfer.copy(allocator, groups[group], source, 1)) return error.OutOfMemory;

            transfer.publish(groups[group], 1);
            target.tags.appendAssumeCapacity(tag);
            target.offsets.appendAssumeCapacity(bases[group]);

            bases[group] += 1;
        }

        return;
    }

    for (counts, 0..) |count, group| {
        if (!transfer.copy(allocator, groups[group], 0, count)) {
            for (counts[0..group], 0..) |size, done| {
                transfer.discard(allocator, groups[done], size);
            }

            return error.OutOfMemory;
        }
    }

    for (counts, 0..) |count, group| transfer.publish(groups[group], count);

    for (tags, offsets) |tag, offset| {
        target.tags.appendAssumeCapacity(tag);
        target.offsets.appendAssumeCapacity(bases[@backingInt(tag)] + offset);
    }
}

pub fn validate(target: anytype, source: anytype) payloads.Error!payloads.Counts(@TypeOf(target)) {
    @setEvalBranchQuota(100_000);

    const View = std.meta.Child(@TypeOf(source));
    const Payloads = @TypeOf(target.payloads);
    const names = @typeInfo(Payloads).@"struct".field_names;
    const Tag = std.meta.Elem(@TypeOf(target.tags.items));
    const fields = @typeInfo(View).@"struct".field_names;

    comptime view.compatible(Tag, std.meta.Elem(@FieldType(View, "tags")));

    var counts: payloads.Counts(@TypeOf(target)) = @splat(0);

    try payloads.checkHeaders(target.tags.items.len, source.tags, source.offsets, &counts, null);

    comptime var column_count: usize = 2;
    var valid = true;

    inline for (names, 0..) |name, index| {
        const Column = @FieldType(Payloads, name);

        column_count += comptime present(View, Column, name);
        valid = valid and validateColumn(Column, source, name, counts[index]);
    }

    if (comptime column_count != fields.len) @compileError("AST import has unknown columns");
    if (!valid) return error.InvalidAst;

    return counts;
}

fn present(comptime View: type, comptime Column: type, comptime prefix: []const u8) usize {
    if (!@hasField(Column, "fields")) return @intFromBool(@hasField(View, prefix));

    var count: usize = 0;
    const Fields = @FieldType(Column, "fields");

    for (@typeInfo(Fields).@"struct".field_names) |name| {
        count += present(View, @FieldType(Fields, name), prefix ++ "_" ++ name);
    }

    return count;
}

inline fn validateColumn(comptime Column: type, source: anytype, comptime prefix: []const u8, count: usize) bool {
    const View = std.meta.Child(@TypeOf(source));

    if (@hasField(Column, "fields")) {
        const Fields = @FieldType(Column, "fields");
        var valid = true;

        inline for (@typeInfo(Fields).@"struct".field_names) |name| {
            valid = valid and validateColumn(@FieldType(Fields, name), source, prefix ++ "_" ++ name, count);
        }

        return valid;
    }

    const Value = std.meta.Elem(@FieldType(@FieldType(Column, "values"), "items"));

    if (Value == void) return true;

    if (@hasField(View, prefix)) {
        comptime view.compatible(Value, std.meta.Elem(@FieldType(View, prefix)));

        return @field(source, prefix).len == count;
    }

    return count == 0;
}
