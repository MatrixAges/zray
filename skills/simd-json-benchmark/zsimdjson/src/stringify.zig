const std = @import("std");
const simd = @import("simd.zig");
const stage1 = @import("stage1.zig");
const tape_dom = @import("tape_dom.zig");
const Vec16 = simd.Vec16;
pub const max_depth: usize = 128;

pub const StringifyError = error{
    DepthLimitExceeded,
    NonFiniteNumber,
    OutOfMemory,
};

const hex_digits = "0123456789abcdef";

fn writeEscapedString(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) error{OutOfMemory}!void {
    try out.append(allocator, '"');

    var start: usize = 0;
    var i: usize = 0;
    const v_32: Vec16 = @splat(32);
    const v_quote: Vec16 = @splat('"');
    const v_bs: Vec16 = @splat('\\');

    while (i + 16 <= text.len) {
        const chunk: Vec16 = text[i..][0..16].*;
        const special = (chunk < v_32) | (chunk == v_quote) | (chunk == v_bs);
        const mask = simd.boolMask16(special);

        if (mask == 0) {
            i += 16;

            continue;
        }

        const hit = i + @ctz(mask);

        if (hit > start) {
            try out.appendSlice(allocator, text[start..hit]);
        }

        try writeEscapeByte(allocator, out, text[hit]);

        i = hit + 1;
        start = i;
    }

    while (i < text.len) : (i += 1) {
        const b = text[i];

        if (b < 32 or b == '"' or b == '\\') {
            if (i > start) {
                try out.appendSlice(allocator, text[start..i]);
            }

            try writeEscapeByte(allocator, out, b);

            start = i + 1;
        }
    }

    if (start < text.len) {
        try out.appendSlice(allocator, text[start..]);
    }

    try out.append(allocator, '"');
}

inline fn writeEscapeByte(allocator: std.mem.Allocator, out: *std.ArrayList(u8), b: u8) error{OutOfMemory}!void {
    switch (b) {
        '"' => try out.appendSlice(allocator, "\\\""),
        '\\' => try out.appendSlice(allocator, "\\\\"),
        0x08 => try out.appendSlice(allocator, "\\b"),
        0x0c => try out.appendSlice(allocator, "\\f"),
        '\n' => try out.appendSlice(allocator, "\\n"),
        '\r' => try out.appendSlice(allocator, "\\r"),
        '\t' => try out.appendSlice(allocator, "\\t"),
        else => {
            const seq = [6]u8{ '\\', 'u', '0', '0', hex_digits[b >> 4], hex_digits[b & 0x0f] };

            try out.appendSlice(allocator, &seq);
        },
    }
}

fn writeNumber(allocator: std.mem.Allocator, out: *std.ArrayList(u8), n: f64) StringifyError!void {
    if (!std.math.isFinite(n)) return error.NonFiniteNumber;

    if (n == 0.0) {
        try out.append(allocator, '0');

        return;
    }

    var buf: [64]u8 = undefined;
    const formatted = std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable;

    try out.appendSlice(allocator, formatted);
}

fn writeIndent(allocator: std.mem.Allocator, out: *std.ArrayList(u8), spaces: usize) error{OutOfMemory}!void {
    try out.append(allocator, '\n');

    if (spaces > 0) {
        const start_len = out.items.len;

        try out.resize(allocator, start_len + spaces);

        @memset(out.items[start_len..], ' ');
    }
}

pub fn stringifyInto(
    comptime JsonValue: type,
    allocator: std.mem.Allocator,
    value: JsonValue,
    indent: ?u8,
) StringifyError![]const u8 {
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(allocator);

    const pretty = indent != null;
    const indent_step: usize = if (indent) |ind| @min(@as(usize, ind), 8) else 0;

    const Frame = struct {
        val: JsonValue,
        idx: usize,
        is_object: bool,
    };

    var stack: [max_depth]Frame = undefined;
    var depth: usize = 0;
    var cur = value;

    outer: while (true) {
        switch (cur) {
            .Null => try out.appendSlice(allocator, "null"),
            .Bool => |b| try out.appendSlice(allocator, if (b) "true" else "false"),
            .Number => |n| try writeNumber(allocator, &out, n),
            .String => |s| try writeEscapedString(allocator, &out, s),
            .Array => |items| {
                if (depth >= max_depth) return error.DepthLimitExceeded;

                if (items.len == 0) {
                    try out.appendSlice(allocator, "[]");
                } else {
                    try out.append(allocator, '[');

                    stack[depth] = .{ .val = cur, .idx = 0, .is_object = false };
                    depth += 1;

                    if (pretty) try writeIndent(allocator, &out, depth * indent_step);

                    cur = items[0];

                    continue :outer;
                }
            },
            .Object => |members| {
                if (depth >= max_depth) return error.DepthLimitExceeded;

                if (members.len == 0) {
                    try out.appendSlice(allocator, "{}");
                } else {
                    try out.append(allocator, '{');

                    stack[depth] = .{ .val = cur, .idx = 0, .is_object = true };
                    depth += 1;

                    if (pretty) try writeIndent(allocator, &out, depth * indent_step);
                    try writeEscapedString(allocator, &out, members[0].key);
                    try out.appendSlice(allocator, if (pretty) ": " else ":");

                    cur = members[0].value;

                    continue :outer;
                }
            },
        }

        while (depth > 0) {
            const top = &stack[depth - 1];
            top.idx += 1;

            if (top.is_object) {
                const members = top.val.Object;

                if (top.idx < members.len) {
                    try out.append(allocator, ',');
                    if (pretty) try writeIndent(allocator, &out, depth * indent_step);
                    try writeEscapedString(allocator, &out, members[top.idx].key);
                    try out.appendSlice(allocator, if (pretty) ": " else ":");

                    cur = members[top.idx].value;

                    continue :outer;
                }

                depth -= 1;

                if (pretty) try writeIndent(allocator, &out, depth * indent_step);
                try out.append(allocator, '}');
            } else {
                const items = top.val.Array;

                if (top.idx < items.len) {
                    try out.append(allocator, ',');
                    if (pretty) try writeIndent(allocator, &out, depth * indent_step);

                    cur = items[top.idx];

                    continue :outer;
                }

                depth -= 1;

                if (pretty) try writeIndent(allocator, &out, depth * indent_step);
                try out.append(allocator, ']');
            }
        }

        break;
    }

    return out.toOwnedSlice(allocator);
}

const thintable_epi8: [256]u64 = blk: {
    @setEvalBranchQuota(10_000);

    var table: [256]u64 = undefined;

    for (0..256) |m| {
        var bytes: [8]u8 = @splat(0x80);
        var out_i: usize = 0;

        for (0..8) |bit| {
            if (((m >> @intCast(bit)) & 1) == 0) {
                bytes[out_i] = @intCast(bit);
                out_i += 1;
            }
        }

        table[m] = @bitCast(bytes);
    }

    break :blk table;
};

inline fn compress8(chunk: Vec16, mask_lo: u8, mask_hi: u8, dst: [*]u8, out_idx: *usize) void {
    const shuf_lo: Vec16 = @bitCast([2]u64{ thintable_epi8[mask_lo], 0x8080808080808080 });
    const shuf_hi: Vec16 = @bitCast([2]u64{ thintable_epi8[mask_hi] +% 0x0808080808080808, 0x8080808080808080 });
    const res_lo = simd.tbl16(chunk, shuf_lo);
    const keep_lo: usize = 8 - @popCount(mask_lo);
    const p_lo: [16]u8 = res_lo;
    dst[out_idx.*..][0..8].* = p_lo[0..8].*;
    out_idx.* += keep_lo;
    const res_hi = simd.tbl16(chunk, shuf_hi);
    const keep_hi: usize = 8 - @popCount(mask_hi);
    const p_hi: [16]u8 = res_hi;
    dst[out_idx.*..][0..8].* = p_hi[0..8].*;
    out_idx.* += keep_hi;
}

/// Fast SIMD JSON minifier (removes whitespace outside strings while preserving exact tokens).
/// Assumes valid UTF-8 JSON; `dst` must have length `>= input.len`.
pub fn minifyInto(input: []const u8, dst: [*]u8) stage1.Stage1Error!usize {
    if (input.len == 0) return error.Empty;

    var str_scanner: struct {
        next_is_escaped: u64 = 0,
        prev_outside_string: u64 = ~@as(u64, 0),
    } = .{};

    var out_idx: usize = 0;
    const full_end = input.len & ~@as(usize, 63);
    // Keep last full block in scalar tail if out_idx + 8 could exceed input.len (only possible when no ws dropped)
    const simd_end = if (full_end >= 64) full_end - 64 else 0;
    var idx: usize = 0;

    while (idx < simd_end) : (idx += 64) {
        const block = simd.Block64.load(input.ptr + idx);
        const backslash = simd.eqMask64(block, '\\');
        const quotes = simd.eqMask64(block, '"');

        const escaped = if (backslash == 0) blk: {
            const e = str_scanner.next_is_escaped;
            str_scanner.next_is_escaped = 0;

            break :blk e;
        } else blk: {
            @branchHint(.unlikely);

            const potential_escape = backslash & ~str_scanner.next_is_escaped;
            const maybe_escaped_and_odd = (potential_escape << 1) | 0xAAAAAAAAAAAAAAAA;
            const escape_and_terminal = (maybe_escaped_and_odd -% potential_escape) ^ 0xAAAAAAAAAAAAAAAA;
            const e = escape_and_terminal ^ (backslash | str_scanner.next_is_escaped);
            str_scanner.next_is_escaped = (escape_and_terminal & backslash) >> 63;

            break :blk e;
        };

        const unescaped_quotes = quotes & ~escaped;
        const outside_string = simd.prefixXor(unescaped_quotes, false) ^ str_scanner.prev_outside_string;

        str_scanner.prev_outside_string = @bitCast(@as(i64, @bitCast(outside_string)) >> 63);

        const cls = simd.classifyBlock64(block);
        const ws_outside = cls.whitespace & outside_string;

        if (ws_outside == 0) {
            @memcpy(dst[out_idx .. out_idx + 64], input[idx .. idx + 64]);

            out_idx += 64;
        } else {
            compress8(block.c0, @truncate(ws_outside), @truncate(ws_outside >> 8), dst, &out_idx);
            compress8(block.c1, @truncate(ws_outside >> 16), @truncate(ws_outside >> 24), dst, &out_idx);
            compress8(block.c2, @truncate(ws_outside >> 32), @truncate(ws_outside >> 40), dst, &out_idx);
            compress8(block.c3, @truncate(ws_outside >> 48), @truncate(ws_outside >> 56), dst, &out_idx);
        }
    }

    // Scalar tail for remaining bytes (at most 127 bytes)
    var in_string = (~str_scanner.prev_outside_string) != 0;
    var esc = str_scanner.next_is_escaped != 0;

    for (input[simd_end..]) |c| {
        if (in_string) {
            dst[out_idx] = c;
            out_idx += 1;

            if (esc) {
                esc = false;
            } else if (c == '\\') {
                esc = true;
            } else if (c == '"') {
                in_string = false;
            }
        } else {
            switch (c) {
                ' ', '\t', '\n', '\r' => {},
                '"' => {
                    dst[out_idx] = c;
                    out_idx += 1;
                    in_string = true;
                },
                else => {
                    dst[out_idx] = c;
                    out_idx += 1;
                },
            }
        }
    }

    return out_idx;
}

/// Serializes a `tape_dom.Document` back to compact JSON using fast buffered writes.
pub fn stringifyTape(allocator: std.mem.Allocator, doc: tape_dom.Document) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(allocator);

    try out.ensureTotalCapacity(allocator, doc.string_buf.len + doc.tape.len * 4);

    const Frame = struct {
        end_idx: usize,
        is_object: bool,
        first: bool,
    };

    var stack: [1024]Frame = undefined;
    var depth: usize = 0;
    var i: usize = 1;
    const end_root = doc.tape.len - 1;
    var num_buf: [64]u8 = undefined;

    while (i < end_root) {
        if (depth > 0) {
            const top = &stack[depth - 1];

            if (i >= top.end_idx - 1) {
                try out.append(allocator, if (top.is_object) '}' else ']');

                depth -= 1;
                i += 1;

                continue;
            }

            if (!top.first) {
                try out.append(allocator, ',');
            } else {
                top.first = false;
            }

            if (top.is_object) {
                const k_elem = tape_dom.Element{ .doc = &doc, .idx = i };
                const k_str = doc.readString(@intCast(k_elem.payload()));

                try writeEscapedString(allocator, &out, k_str);
                try out.append(allocator, ':');

                i += 1;
            }
        }

        const elem = tape_dom.Element{ .doc = &doc, .idx = i };

        switch (elem.kind()) {
            .start_object => {
                try out.append(allocator, '{');

                const end_idx: usize = @intCast(doc.tape[i] & 0xFFFF_FFFF);

                if (end_idx == i + 2) {
                    try out.append(allocator, '}');

                    i = end_idx;
                } else {
                    stack[depth] = .{ .end_idx = end_idx, .is_object = true, .first = true };
                    depth += 1;
                    i += 1;
                }
            },
            .start_array => {
                try out.append(allocator, '[');

                const end_idx: usize = @intCast(doc.tape[i] & 0xFFFF_FFFF);

                if (end_idx == i + 2) {
                    try out.append(allocator, ']');

                    i = end_idx;
                } else {
                    stack[depth] = .{ .end_idx = end_idx, .is_object = false, .first = true };
                    depth += 1;
                    i += 1;
                }
            },
            .string => {
                try writeEscapedString(allocator, &out, doc.readString(@intCast(elem.payload())));

                i += 1;
            },
            .int64 => {
                const v: i64 = @bitCast(doc.tape[i + 1]);
                const s = std.fmt.bufPrint(&num_buf, "{d}", .{v}) catch unreachable;

                try out.appendSlice(allocator, s);

                i += 2;
            },
            .uint64 => {
                const v = doc.tape[i + 1];
                const s = std.fmt.bufPrint(&num_buf, "{d}", .{v}) catch unreachable;

                try out.appendSlice(allocator, s);

                i += 2;
            },
            .double => {
                const v: f64 = @bitCast(doc.tape[i + 1]);

                if (v == 0.0) {
                    try out.append(allocator, '0');
                } else {
                    const s = std.fmt.bufPrint(&num_buf, "{d}", .{v}) catch unreachable;

                    try out.appendSlice(allocator, s);
                }

                i += 2;
            },
            .bool_true => {
                try out.appendSlice(allocator, "true");

                i += 1;
            },
            .bool_false => {
                try out.appendSlice(allocator, "false");

                i += 1;
            },
            .null_value => {
                try out.appendSlice(allocator, "null");

                i += 1;
            },
            else => i += 1,
        }
    }

    return out.toOwnedSlice(allocator);
}
