const std = @import("std");
const ondemand = @import("ondemand.zig");
const string = @import("string.zig");
const number = @import("number.zig");

pub const TypedError = ondemand.OnDemandError || error{
    MissingField,
    UnknownField,
    DepthLimitExceeded,
    Overflow,
    InvalidEnumTag,
};

pub const TypedOptions = struct {
    ignore_unknown_fields: bool = true,
    zero_copy_strings: bool = true,
    max_depth: usize = 128,
};

/// Comptime O(1) field name matcher: dispatches on `key.len` first, then recursively
/// splits collisions by the highest-entropy byte offset, finishing with `std.mem.eql`.
pub fn matchFieldName(comptime names: []const []const u8, key: []const u8) ?usize {
    if (names.len == 0) return null;

    @setEvalBranchQuota(50_000);

    const min_len = comptime blk: {
        var m: usize = names[0].len;

        for (names[1..]) |n| m = @min(m, n.len);

        break :blk m;
    };

    const max_len = comptime blk: {
        var m: usize = names[0].len;

        for (names[1..]) |n| m = @max(m, n.len);

        break :blk m;
    };

    if (key.len < min_len or key.len > max_len) return null;

    switch (key.len) {
        inline min_len...max_len => |len| {
            const bucket = comptime blk: {
                var cnt: usize = 0;

                for (names) |n| {
                    if (n.len == len) cnt += 1;
                }

                var arr: [cnt]usize = undefined;
                var k: usize = 0;

                for (names, 0..) |n, idx| {
                    if (n.len == len) {
                        arr[k] = idx;
                        k += 1;
                    }
                }

                break :blk arr;
            };

            if (bucket.len == 0) return null;

            if (bucket.len == 1) {
                const idx = bucket[0];

                return if (std.mem.eql(u8, key, names[idx])) idx else null;
            }

            if (len == 0) return bucket[0];

            // Find the single byte offset in 0..len that minimizes max collision count
            const disc = comptime blk: {
                var best_pos: usize = 0;
                var best_max_group: usize = bucket.len + 1;

                for (0..len) |pos| {
                    var counts: [256]u16 = @splat(0);
                    var max_g: usize = 0;

                    for (bucket) |idx| {
                        const b = names[idx][pos];
                        counts[b] += 1;

                        if (counts[b] > max_g) max_g = counts[b];
                    }

                    if (max_g < best_max_group) {
                        best_max_group = max_g;
                        best_pos = pos;
                    }
                }

                break :blk best_pos;
            };

            const c = key[disc];

            // Linear check across bucket only for entries matching `key[disc]`
            inline for (bucket) |idx| {
                if (names[idx][disc] == c) {
                    if (std.mem.eql(u8, key, names[idx])) return idx;
                }
            }

            return null;
        },
        else => return null,
    }
}

pub fn parseTyped(
    comptime T: type,
    parser: *ondemand.Parser,
    input: []const u8,
    allocator: std.mem.Allocator,
    comptime options: TypedOptions,
) TypedError!T {
    var doc = try parser.iterate(input);
    const val = try decodeValue(T, &doc.it, allocator, options, 0);

    if (!doc.it.atEnd()) return error.TapeError;

    return val;
}

pub fn parseTypedPadded(
    comptime T: type,
    parser: *ondemand.Parser,
    padded: ondemand.PaddedBuffer,
    allocator: std.mem.Allocator,
    comptime options: TypedOptions,
) TypedError!T {
    var doc = try parser.iteratePadded(padded);
    const val = try decodeValue(T, &doc.it, allocator, options, 0);

    if (!doc.it.atEnd()) return error.TapeError;

    return val;
}

pub fn decodeValue(
    comptime T: type,
    it: *ondemand.JsonIterator,
    allocator: std.mem.Allocator,
    comptime options: TypedOptions,
    depth: usize,
) TypedError!T {
    if (it.atEnd()) return error.Incomplete;

    const info = @typeInfo(T);

    switch (info) {
        .bool => {
            const off = it.currentOffset();
            it.pos += 1;
            const v = try it.readBoolAt(off);
            it.depth -= 1;

            return v;
        },
        .int => |int_info| {
            const off = it.currentOffset();
            it.pos += 1;

            if (int_info.signedness == .signed) {
                const raw = try it.readInt64At(off);

                it.depth -= 1;

                return std.math.cast(T, raw) orelse return error.Overflow;
            } else {
                const raw = try it.readUint64At(off);

                it.depth -= 1;

                return std.math.cast(T, raw) orelse return error.Overflow;
            }
        },
        .float => {
            const off = it.currentOffset();
            it.pos += 1;
            const raw = try it.readDoubleAt(off);
            it.depth -= 1;

            return @floatCast(raw);
        },
        .optional => |opt| {
            const off = it.currentOffset();

            if (it.isNullAt(off)) {
                it.pos += 1;
                it.depth -= 1;

                return null;
            }

            return try decodeValue(opt.child, it, allocator, options, depth);
        },
        .pointer => |ptr| {
            if (ptr.size == .slice and ptr.child == u8) {
                const off = it.currentOffset();

                if (it.buf[off] != '"') return error.IncorrectType;

                it.pos += 1;
                const before_loc = it.string_loc;
                const s = try it.readStringAt(off);
                const from_scratch = @intFromPtr(it.string_loc) != @intFromPtr(before_loc);

                it.depth -= 1;

                if (options.zero_copy_strings and !from_scratch) {
                    return if (T == []const u8) s else try allocator.dupe(u8, s);
                }

                return try allocator.dupe(u8, s);
            }

            if (ptr.size == .slice) {
                return try decodeSlice(ptr.child, it, allocator, options, depth);
            }

            @compileError("Unsupported pointer type in zsimdjson.typed: " ++ @typeName(T));
        },
        .array => |arr| {
            if (it.currentChar() != '[') return error.IncorrectType;
            if (depth >= options.max_depth) return error.DepthLimitExceeded;

            it.pos += 1;
            const arr_depth = it.depth;
            var result: [arr.len]arr.child = undefined;

            if (it.atEnd()) return error.Incomplete;

            if (it.currentChar() == ']') {
                if (arr.len != 0) return error.Incomplete;

                it.pos += 1;
                it.depth -= 1;

                return result;
            }

            for (&result, 0..) |*slot, idx| {
                if (idx > 0) {
                    if (it.atEnd()) return error.Incomplete;
                    if (it.currentChar() != ',') return error.TapeError;

                    it.pos += 1;
                }

                it.depth += 1;
                slot.* = try decodeValue(arr.child, it, allocator, options, depth + 1);
            }

            if (it.atEnd()) return error.Incomplete;
            if (it.currentChar() != ']') return error.TapeError;

            it.pos += 1;
            it.depth = arr_depth - 1;

            return result;
        },
        .@"enum" => |e| {
            const off = it.currentOffset();

            if (it.buf[off] != '"') return error.IncorrectType;

            it.pos += 1;
            const s = try it.readStringAt(off);
            it.depth -= 1;

            const names = comptime blk: {
                var arr: [e.field_names.len][]const u8 = undefined;

                for (e.field_names, 0..) |name, i| arr[i] = name;

                break :blk arr;
            };

            const matched = matchFieldName(&names, s) orelse return error.InvalidEnumTag;

            inline for (e.field_values, 0..) |val, i| {
                if (i == matched) return @enumFromInt(val);
            }

            return error.InvalidEnumTag;
        },
        .@"struct" => return try decodeStruct(T, it, allocator, options, depth),
        else => @compileError("Unsupported type in zsimdjson.typed: " ++ @typeName(T)),
    }
}

fn decodeSlice(
    comptime Child: type,
    it: *ondemand.JsonIterator,
    allocator: std.mem.Allocator,
    comptime options: TypedOptions,
    depth: usize,
) TypedError![]Child {
    if (it.currentChar() != '[') return error.IncorrectType;
    if (depth >= options.max_depth) return error.DepthLimitExceeded;

    it.pos += 1;

    const arr_depth = it.depth;

    if (it.atEnd()) return error.Incomplete;

    if (it.currentChar() == ']') {
        it.pos += 1;
        it.depth -= 1;

        return &.{};
    }

    var list: std.ArrayList(Child) = .empty;

    errdefer list.deinit(allocator);

    while (true) {
        it.depth += 1;
        const elem = try decodeValue(Child, it, allocator, options, depth + 1);

        try list.append(allocator, elem);

        if (it.atEnd()) return error.Incomplete;

        const sep = it.currentChar();

        it.pos += 1;

        if (sep == ']') {
            it.depth = arr_depth - 1;

            return list.toOwnedSlice(allocator);
        }

        if (sep != ',') return error.TapeError;
    }
}

fn decodeStruct(
    comptime T: type,
    it: *ondemand.JsonIterator,
    allocator: std.mem.Allocator,
    comptime options: TypedOptions,
    depth: usize,
) TypedError!T {
    const st = @typeInfo(T).@"struct";
    const field_count = st.field_names.len;

    if (it.currentChar() != '{') return error.IncorrectType;
    if (depth >= options.max_depth) return error.DepthLimitExceeded;

    it.pos += 1;
    const obj_depth = it.depth;
    var out: T = undefined;
    var seen: std.StaticBitSet(field_count) = .empty;

    // Initialize defaults and optionals
    inline for (st.field_names, st.field_types, st.field_attrs, 0..) |fname, ftype, fattr, i| {
        if (fattr.defaultValue(ftype)) |def| {
            @field(out, fname) = def;
            seen.set(i);
        } else if (@typeInfo(ftype) == .optional) {
            @field(out, fname) = null;
            seen.set(i);
        }
    }

    const field_names = comptime blk: {
        var arr: [field_count][]const u8 = undefined;

        for (st.field_names, 0..) |fname, i| arr[i] = fname;

        break :blk arr;
    };

    if (it.atEnd()) return error.Incomplete;

    if (it.currentChar() == '}') {
        it.pos += 1;
        it.depth = obj_depth - 1;

        if (seen.count() != field_count) return error.MissingField;

        return out;
    }

    while (true) {
        if (it.atEnd()) return error.Incomplete;

        const key_off = it.currentOffset();

        if (it.buf[key_off] != '"') return error.TapeError;

        const raw_key = try readKeyFast(it, key_off);

        it.pos += 1;

        if (it.atEnd()) return error.Incomplete;
        if (it.currentChar() != ':') return error.TapeError;

        it.pos += 1;
        it.depth += 1;

        if (matchFieldName(&field_names, raw_key)) |field_idx| {
            switch (field_idx) {
                inline 0...field_count - 1 => |fi| {
                    @field(out, st.field_names[fi]) = try decodeValue(
                        st.field_types[fi],
                        it,
                        allocator,
                        options,
                        depth + 1,
                    );

                    seen.set(fi);
                },
                else => unreachable,
            }
        } else {
            if (!options.ignore_unknown_fields) return error.UnknownField;
            try it.skipValue(obj_depth);
        }

        if (it.atEnd()) return error.Incomplete;

        const sep = it.currentChar();

        it.pos += 1;

        if (sep == '}') {
            it.depth = obj_depth - 1;

            if (seen.count() != field_count) return error.MissingField;

            return out;
        }

        if (sep != ',') return error.TapeError;
    }
}

inline fn readKeyFast(it: *ondemand.JsonIterator, key_off: usize) ondemand.OnDemandError![]const u8 {
    const start = key_off + 1;

    if (it.padded or start + 32 <= it.len) {
        const bq = string.BackslashAndQuote.find32(it.buf + start);

        if (bq.hasQuoteFirst()) {
            return (it.buf + start)[0..bq.quoteIndex()];
        }
    }

    return it.readStringAt(key_off);
}
