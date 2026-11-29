const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const payloads = @import("import_payloads.zig");
const transfer = zx.memory.column_transfer;
const Fields = @import("stored.zig").Fields;
const generated = @import("genz_options").generated_analysis;
pub const Error = std.mem.Allocator.Error || error{InvalidAst};
const default_value: ?node.ExpressionId = null;
const comptime_parameter = false;

/// Imports complete field columns and owns their text in the target allocator.
pub fn append(allocator: std.mem.Allocator, target: anytype, source: anytype) Error!void {
    _ = try appendFields(allocator, target, source, false);
}

/// Text must outlive the target; field descriptors receive owned column storage.
pub fn appendBorrowingText(allocator: std.mem.Allocator, target: anytype, source: anytype) Error!Fields {
    return appendFields(allocator, target, source, true);
}

/// Materializes standalone fields; borrowed text must outlive the returned descriptors.
pub fn materializeBorrowingText(allocator: std.mem.Allocator, source: anytype) Error![]const node.Field {
    if (generated) {
        const entry = @import("generated_node_materialize_fields");
        const Input = std.meta.Child(entry.Input);
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var scratch_buf: [1024]u8 = undefined;
        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());
        const fields = zx.columns.view(Input, source);
        const result = zx.columns.invoke(entry.executeValue, fallback.allocator(), &fields) catch |err| return payloads.failure(err);

        if (!result.valid) return error.InvalidAst;

        const materialized = try allocator.alloc(node.Field, result.fields.len);

        for (materialized, result.fields) |*item, field| item.* = .{
            .name = field.name,
            .value = @fromBackingInt(field.value),
            .default_value = if (field.default_value) |id| @fromBackingInt(id) else null,
            .comptime_parameter = field.comptime_parameter,
        };

        return materialized;
    }

    const count = source.name.len;

    inline for (@typeInfo(std.meta.Child(@TypeOf(source))).@"struct".field_names) |name| {
        if (@field(source, name).len != count) return error.InvalidAst;
    }

    const result = try allocator.alloc(node.Field, count);

    for (result, 0..) |*item, index| item.* = .{
        .name = source.name[index],
        .value = @fromBackingInt(source.value[index]),
        .default_value = if (source.default_value[index]) |id| @fromBackingInt(id) else null,
        .comptime_parameter = source.comptime_parameter[index],
    };

    return result;
}

fn appendFields(allocator: std.mem.Allocator, target: anytype, source: anytype, comptime borrow_text: bool) Error!Fields {
    const count = source.name.len;

    if (generated) {
        const first = target.count();
        const columns = bindColumns(target, source, borrow_text);

        try payloads.Plain.append(allocator, &columns, count, first, borrow_text);

        return .{ .start = @intCast(first), .len = @intCast(count) };
    }

    if (source.value.len != count) return error.InvalidAst;
    if (source.default_value.len != 0 and source.default_value.len != count) return error.InvalidAst;
    if (source.comptime_parameter.len != 0 and source.comptime_parameter.len != count) return error.InvalidAst;
    if (count > std.math.maxInt(u32) - target.count()) return error.OutOfMemory;

    const start: u32 = @intCast(target.count());

    try target.reserve(allocator, count);

    for (0..count) |index| target.append(node.Field{
        .name = if (comptime borrow_text) source.name[index] else try allocator.dupe(u8, source.name[index]),
        .value = @fromBackingInt(source.value[index]),
        .default_value = if (source.default_value.len == 0) default_value else if (source.default_value[index]) |id| @fromBackingInt(id) else null,
        .comptime_parameter = if (source.comptime_parameter.len == 0) comptime_parameter else source.comptime_parameter[index],
    });

    return .{ .start = start, .len = @intCast(count) };
}

pub fn bindColumns(target: anytype, source: anytype, comptime borrow_text: bool) [4]transfer.Column {
    const defaults = &target.fields.default_value.values;
    const parameters = &target.fields.comptime_parameter.values;

    return .{
        transfer.bind(&target.fields.name.values, source.name, true, borrow_text),
        transfer.bind(&target.fields.value.values, source.value, false, true),
        if (source.default_value.len == 0 and source.name.len != 0)
            transfer.repeat(defaults, &default_value)
        else
            transfer.bind(defaults, source.default_value, false, true),
        if (source.comptime_parameter.len == 0 and source.name.len != 0)
            transfer.repeat(parameters, &comptime_parameter)
        else
            transfer.bind(parameters, source.comptime_parameter, false, true),
    };
}

pub fn appendArms(allocator: std.mem.Allocator, target: anytype, source: anytype) Error!void {
    const count = source.value.len;

    if (generated) {
        const columns = [_]transfer.Column{
            transfer.bind(&target.fields.value.values, source.value, false, true),
            transfer.bind(&target.fields.capture.values, source.capture, true, false),
            transfer.bind(&target.fields.result.values, source.result, false, true),
        };

        return payloads.Plain.append(allocator, &columns, count, target.count(), false);
    }

    inline for (@typeInfo(std.meta.Child(@TypeOf(source))).@"struct".field_names) |name| {
        if (@field(source, name).len != count) return error.InvalidAst;
    }

    if (count > std.math.maxInt(u32) - target.count()) return error.OutOfMemory;
    try target.reserve(allocator, count);

    for (0..count) |index| target.append(node.SelectionArm{
        .value = if (source.value[index]) |id| @fromBackingInt(id) else null,
        .capture = if (source.capture[index]) |text| try allocator.dupe(u8, text) else null,
        .result = @fromBackingInt(source.result[index]),
    });
}
