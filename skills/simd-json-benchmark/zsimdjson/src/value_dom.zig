const std = @import("std");
const stage1 = @import("stage1.zig");
const number = @import("number.zig");
const string = @import("string.zig");
pub const max_depth: usize = 128;

pub const ParseError = error{
    DepthLimitExceeded,
    InvalidJson,
    InvalidUnicodeEscape,
    OutOfMemory,
    UnexpectedEndOfInput,
    UnexpectedToken,
};

pub fn deinitValueInto(comptime JsonValue: type, allocator: std.mem.Allocator, value: JsonValue, source: []const u8) void {
    const src_start = @intFromPtr(source.ptr);
    const src_end = src_start + source.len;

    switch (value) {
        .Null, .Bool, .Number => {},
        .String => |s| {
            const p = @intFromPtr(s.ptr);

            if (s.len > 0 and (p < src_start or p >= src_end)) {
                allocator.free(s);
            }
        },
        .Array => |items| {
            for (items) |item| deinitValueInto(JsonValue, allocator, item, source);
            if (items.len > 0) allocator.free(items);
        },
        .Object => |members| {
            for (members) |m| {
                const kp = @intFromPtr(m.key.ptr);

                if (m.key.len > 0 and (kp < src_start or kp >= src_end)) {
                    allocator.free(m.key);
                }

                deinitValueInto(JsonValue, allocator, m.value, source);
            }

            if (members.len > 0) allocator.free(members);
        },
    }
}

fn freeSliceIfHeap(allocator: std.mem.Allocator, s: []const u8, source: []const u8) void {
    if (s.len == 0) return;

    const p = @intFromPtr(s.ptr);
    const src_start = @intFromPtr(source.ptr);
    const src_end = src_start + source.len;

    if (p < src_start or p >= src_end) {
        allocator.free(s);
    }
}

pub fn parseInto(
    comptime JsonValue: type,
    comptime JsonMember: type,
    allocator: std.mem.Allocator,
    input: []const u8,
) ParseError!JsonValue {
    if (input.len == 0) return error.UnexpectedEndOfInput;

    const indices = try allocator.alloc(u32, input.len + 64 + 8);

    defer allocator.free(indices);

    const n_structurals = stage1.Indexer(.{}).indexUnpadded(input, indices.ptr) catch |err| switch (err) {
        error.Empty, error.UnclosedString => return error.UnexpectedEndOfInput,
        error.InvalidUtf8, error.UnescapedChars => return error.InvalidJson,
    };

    const Frame = union(enum) {
        array: std.ArrayList(JsonValue),
        object: struct {
            members: std.ArrayList(JsonMember),
            pending_key: ?[]const u8,
        },
    };

    var stack: [max_depth]Frame = undefined;
    var depth: usize = 0;

    errdefer {
        var d = depth;

        while (d > 0) {
            d -= 1;

            switch (stack[d]) {
                .array => |*arr| {
                    for (arr.items) |item| deinitValueInto(JsonValue, allocator, item, input);

                    arr.deinit(allocator);
                },
                .object => |*obj| {
                    if (obj.pending_key) |k| freeSliceIfHeap(allocator, k, input);

                    for (obj.members.items) |m| {
                        freeSliceIfHeap(allocator, m.key, input);
                        deinitValueInto(JsonValue, allocator, m.value, input);
                    }

                    obj.members.deinit(allocator);
                },
            }
        }
    }

    var pos: usize = 0;
    var root_val: JsonValue = .Null;

    const State = enum {
        value,
        object_key,
        object_colon,
        object_continue,
        array_continue,
        finish_value,
    };

    var current_val: JsonValue = .Null;

    state: switch (State.value) {
        .value => {
            if (pos >= n_structurals) return error.UnexpectedEndOfInput;

            const idx = indices[pos];

            pos += 1;

            const ch = input[idx];

            switch (ch) {
                '{' => {
                    if (depth >= max_depth) return error.DepthLimitExceeded;

                    if (pos < n_structurals and input[indices[pos]] == '}') {
                        pos += 1;
                        current_val = .{ .Object = &.{} };

                        continue :state .finish_value;
                    }

                    stack[depth] = .{ .object = .{ .members = .empty, .pending_key = null } };
                    depth += 1;

                    continue :state .object_key;
                },
                '[' => {
                    if (depth >= max_depth) return error.DepthLimitExceeded;

                    if (pos < n_structurals and input[indices[pos]] == ']') {
                        pos += 1;
                        current_val = .{ .Array = &.{} };

                        continue :state .finish_value;
                    }

                    stack[depth] = .{ .array = .empty };
                    depth += 1;

                    continue :state .value;
                },
                '"' => {
                    const upper = if (pos < n_structurals) indices[pos] else input.len;
                    const decoded = decodeStringToken(allocator, input, idx, upper) catch |err| return err;

                    current_val = .{ .String = decoded };

                    continue :state .finish_value;
                },
                't' => {
                    try checkLiteral(input, idx, "true");

                    current_val = .{ .Bool = true };

                    continue :state .finish_value;
                },
                'f' => {
                    try checkLiteral(input, idx, "false");

                    current_val = .{ .Bool = false };

                    continue :state .finish_value;
                },
                'n' => {
                    try checkLiteral(input, idx, "null");

                    current_val = .Null;

                    continue :state .finish_value;
                },
                '-', '0'...'9' => {
                    const next_off: usize = if (pos < n_structurals) indices[pos] else input.len;
                    const res = number.parseF64Slice(input, idx) catch return error.InvalidJson;

                    // Verify number consumed up to structural boundary (no trailing garbage before next structural)
                    if (res.next < next_off and !onlyWhitespace(input[res.next..next_off])) {
                        return error.InvalidJson;
                    }

                    current_val = .{ .Number = res.value };

                    continue :state .finish_value;
                },
                else => return error.UnexpectedToken,
            }
        },
        .object_key => {
            if (pos >= n_structurals) return error.UnexpectedEndOfInput;

            const kidx = indices[pos];

            pos += 1;

            if (input[kidx] != '"') return error.UnexpectedToken;

            const upper = if (pos < n_structurals) indices[pos] else input.len;
            const key = decodeStringToken(allocator, input, kidx, upper) catch |err| return err;

            stack[depth - 1].object.pending_key = key;

            continue :state .object_colon;
        },
        .object_colon => {
            if (pos >= n_structurals) return error.UnexpectedEndOfInput;
            if (input[indices[pos]] != ':') return error.UnexpectedToken;

            pos += 1;

            continue :state .value;
        },
        .finish_value => {
            if (depth == 0) {
                root_val = current_val;

                if (pos != n_structurals) {
                    deinitValueInto(JsonValue, allocator, root_val, input);

                    return error.UnexpectedToken;
                }

                return root_val;
            }

            switch (stack[depth - 1]) {
                .array => |*arr| {
                    {
                        errdefer deinitValueInto(JsonValue, allocator, current_val, input);

                        try arr.append(allocator, current_val);
                    }

                    continue :state .array_continue;
                },
                .object => |*obj| {
                    const key = obj.pending_key.?;

                    {
                        errdefer deinitValueInto(JsonValue, allocator, current_val, input);

                        try obj.members.append(allocator, .{ .key = key, .value = current_val });
                    }

                    obj.pending_key = null;

                    continue :state .object_continue;
                },
            }
        },
        .object_continue => {
            if (pos >= n_structurals) return error.UnexpectedEndOfInput;

            const c = input[indices[pos]];

            pos += 1;

            switch (c) {
                ',' => continue :state .object_key,
                '}' => {
                    const owned = try stack[depth - 1].object.members.toOwnedSlice(allocator);
                    depth -= 1;
                    current_val = .{ .Object = owned };

                    continue :state .finish_value;
                },
                else => return error.UnexpectedToken,
            }
        },
        .array_continue => {
            if (pos >= n_structurals) return error.UnexpectedEndOfInput;

            const c = input[indices[pos]];

            pos += 1;

            switch (c) {
                ',' => continue :state .value,
                ']' => {
                    const owned = try stack[depth - 1].array.toOwnedSlice(allocator);
                    depth -= 1;
                    current_val = .{ .Array = owned };

                    continue :state .finish_value;
                },
                else => return error.UnexpectedToken,
            }
        },
    }
}

fn decodeStringToken(allocator: std.mem.Allocator, input: []const u8, quote_idx: usize, upper: usize) ParseError![]const u8 {
    const res = string.scanOrDecodeUnpadded(allocator, input, quote_idx + 1, upper) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidUnicodeEscape => return error.InvalidUnicodeEscape,
        error.InvalidEscape, error.UnescapedControlChar => return error.InvalidJson,
        error.UnexpectedEndOfInput => return error.UnexpectedEndOfInput,
    };

    return res.slice;
}

fn checkLiteral(input: []const u8, start: usize, comptime expected: []const u8) ParseError!void {
    if (start + expected.len > input.len) {
        // Check matching prefix before EOF to distinguish "trux" (UnexpectedToken) from "tru" (UnexpectedEndOfInput)
        for (input[start..], 0..) |ch, i| {
            if (ch != expected[i]) return error.UnexpectedToken;
        }

        return error.UnexpectedEndOfInput;
    }

    if (!std.mem.eql(u8, input[start .. start + expected.len], expected)) {
        return error.UnexpectedToken;
    }

    const after = start + expected.len;

    if (after < input.len and !number.is_structural_or_whitespace[input[after]]) {
        return error.UnexpectedToken;
    }
}

inline fn onlyWhitespace(slice: []const u8) bool {
    for (slice) |c| {
        switch (c) {
            ' ', '\t', '\n', '\r' => {},
            else => return false,
        }
    }

    return true;
}
