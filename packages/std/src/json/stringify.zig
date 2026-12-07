const std = @import("std");
const max_depth = @import("parse.zig").max_depth;

pub const Error = error{
    DepthLimitExceeded,
    NonFiniteNumber,
    OutOfMemory,
};

pub fn stringifyInto(
    comptime ValueType: type,
    allocator: std.mem.Allocator,
    value: ValueType,
    indent: ?u8,
) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(allocator);

    const step: ?usize = if (indent) |raw| @min(@as(usize, raw), 8) else null;

    try writeValue(ValueType, allocator, &out, value, step, 0);

    return try out.toOwnedSlice(allocator);
}

fn writeValue(
    comptime ValueType: type,
    allocator: std.mem.Allocator,
    out: *std.ArrayList(u8),
    value: ValueType,
    indent: ?usize,
    depth: usize,
) Error!void {
    switch (value) {
        .Null => try out.appendSlice(allocator, "null"),
        .Bool => |b| try out.appendSlice(allocator, if (b) "true" else "false"),
        .Number => |n| try writeNumber(allocator, out, n),
        .String => |s| try writeString(allocator, out, s),
        .Array => |items| {
            if (depth >= max_depth) return error.DepthLimitExceeded;

            if (items.len == 0) {
                try out.appendSlice(allocator, "[]");

                return;
            }

            try out.append(allocator, '[');

            for (items, 0..) |item, index| {
                if (index != 0) try out.append(allocator, ',');

                if (indent) |step| {
                    try out.append(allocator, '\n');
                    try writeIndent(allocator, out, (depth + 1) * step);
                }

                try writeValue(ValueType, allocator, out, item, indent, depth + 1);
            }

            if (indent) |step| {
                try out.append(allocator, '\n');
                try writeIndent(allocator, out, depth * step);
            }

            try out.append(allocator, ']');
        },
        .Object => |members| {
            if (depth >= max_depth) return error.DepthLimitExceeded;

            if (members.len == 0) {
                try out.appendSlice(allocator, "{}");

                return;
            }

            try out.append(allocator, '{');

            for (members, 0..) |member, index| {
                if (index != 0) try out.append(allocator, ',');

                if (indent) |step| {
                    try out.append(allocator, '\n');
                    try writeIndent(allocator, out, (depth + 1) * step);
                }

                try writeString(allocator, out, member.key);
                try out.append(allocator, ':');
                if (indent != null) try out.append(allocator, ' ');
                try writeValue(ValueType, allocator, out, member.value, indent, depth + 1);
            }

            if (indent) |step| {
                try out.append(allocator, '\n');
                try writeIndent(allocator, out, depth * step);
            }

            try out.append(allocator, '}');
        },
    }
}

fn writeNumber(allocator: std.mem.Allocator, out: *std.ArrayList(u8), number: f64) Error!void {
    if (std.math.isNan(number) or std.math.isInf(number)) return error.NonFiniteNumber;

    if (number == 0.0) {
        try out.append(allocator, '0');

        return;
    }

    var buf: [128]u8 = undefined;
    const formatted = std.fmt.bufPrint(&buf, "{d}", .{number}) catch unreachable;

    try out.appendSlice(allocator, formatted);
}

fn writeString(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) !void {
    try out.append(allocator, '"');

    var safe_start: usize = 0;

    for (text, 0..) |ch, index| {
        const escape: ?[]const u8 = switch (ch) {
            '"' => "\\\"",
            '\\' => "\\\\",
            '\x08' => "\\b",
            '\x0c' => "\\f",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            0x00...0x07, 0x0b, 0x0e...0x1f => null,
            else => continue,
        };

        if (index > safe_start) {
            try out.appendSlice(allocator, text[safe_start..index]);
        }

        if (escape) |seq| {
            try out.appendSlice(allocator, seq);
        } else {
            const hex = "0123456789abcdef";
            const encoded = [_]u8{ '\\', 'u', '0', '0', hex[ch >> 4], hex[ch & 0x0f] };

            try out.appendSlice(allocator, &encoded);
        }

        safe_start = index + 1;
    }

    if (text.len > safe_start) {
        try out.appendSlice(allocator, text[safe_start..]);
    }

    try out.append(allocator, '"');
}

fn writeIndent(allocator: std.mem.Allocator, out: *std.ArrayList(u8), count: usize) !void {
    const spaces = "        ";
    var remaining = count;

    while (remaining >= spaces.len) : (remaining -= spaces.len) {
        try out.appendSlice(allocator, spaces);
    }

    if (remaining != 0) {
        try out.appendSlice(allocator, spaces[0..remaining]);
    }
}
