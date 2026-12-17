const std = @import("std");
const simd = @import("simd.zig");
const stage1 = @import("stage1.zig");
const number = @import("number.zig");
const string = @import("string.zig");

pub const ParseError = stage1.Stage1Error || error{
    TapeError,
    NumberError,
    BigIntError,
    StringError,
    InvalidUnicodeEscape,
    DepthLimitExceeded,
    TrailingContent,
    Incomplete,
    AtomError,
    OutOfMemory,
};

pub const TapeType = enum(u8) {
    root = 'r',
    start_array = '[',
    end_array = ']',
    start_object = '{',
    end_object = '}',
    string = '"',
    int64 = 'l',
    uint64 = 'u',
    double = 'd',
    bool_true = 't',
    bool_false = 'f',
    null_value = 'n',
};

const OpenContainer = struct {
    tape_index: u32,
    count: u32,
};

pub const PaddedBuffer = struct {
    data: []u8,
    len: usize,
    pub fn initFromSlice(allocator: std.mem.Allocator, input: []const u8) error{OutOfMemory}!PaddedBuffer {
        const buf = try allocator.alloc(u8, input.len + simd.padding);

        @memcpy(buf[0..input.len], input);
        @memset(buf[input.len..], ' ');

        return .{ .data = buf, .len = input.len };
    }
    pub fn alloc(allocator: std.mem.Allocator, len: usize) error{OutOfMemory}!PaddedBuffer {
        const buf = try allocator.alloc(u8, len + simd.padding);

        @memset(buf[len..], ' ');

        return .{ .data = buf, .len = len };
    }
    pub fn deinit(self: *PaddedBuffer, allocator: std.mem.Allocator) void {
        allocator.free(self.data);

        self.* = undefined;
    }

    pub inline fn slice(self: *const PaddedBuffer) []const u8 {
        return self.data[0..self.len];
    }
};

pub const Element = struct {
    doc: *const Document,
    idx: usize,
    pub inline fn kind(self: Element) TapeType {
        return @enumFromInt(@as(u8, @truncate(self.doc.tape[self.idx] >> 56)));
    }
    pub inline fn payload(self: Element) u64 {
        return self.doc.tape[self.idx] & 0x00FF_FFFF_FFFF_FFFF;
    }

    pub inline fn isNull(self: Element) bool {
        return self.kind() == .null_value;
    }

    pub inline fn getBool(self: Element) error{IncorrectType}!bool {
        return switch (self.kind()) {
            .bool_true => true,
            .bool_false => false,
            else => error.IncorrectType,
        };
    }

    pub inline fn getInt64(self: Element) error{IncorrectType}!i64 {
        return switch (self.kind()) {
            .int64 => @bitCast(self.doc.tape[self.idx + 1]),
            .uint64 => {
                const u = self.doc.tape[self.idx + 1];

                if (u > @as(u64, std.math.maxInt(i64))) return error.IncorrectType;

                return @intCast(u);
            },
            else => error.IncorrectType,
        };
    }

    pub inline fn getUint64(self: Element) error{IncorrectType}!u64 {
        return switch (self.kind()) {
            .uint64 => self.doc.tape[self.idx + 1],
            .int64 => {
                const v: i64 = @bitCast(self.doc.tape[self.idx + 1]);

                if (v < 0) return error.IncorrectType;

                return @intCast(v);
            },
            else => error.IncorrectType,
        };
    }

    pub inline fn getDouble(self: Element) error{IncorrectType}!f64 {
        return switch (self.kind()) {
            .double => @bitCast(self.doc.tape[self.idx + 1]),
            .int64 => @floatFromInt(@as(i64, @bitCast(self.doc.tape[self.idx + 1]))),
            .uint64 => @floatFromInt(self.doc.tape[self.idx + 1]),
            else => error.IncorrectType,
        };
    }

    pub inline fn getString(self: Element) error{IncorrectType}![]const u8 {
        if (self.kind() != .string) return error.IncorrectType;

        return self.doc.readString(@intCast(self.payload()));
    }

    pub inline fn getArray(self: Element) error{IncorrectType}!Array {
        if (self.kind() != .start_array) return error.IncorrectType;

        return .{ .doc = self.doc, .start_idx = self.idx };
    }

    pub inline fn getObject(self: Element) error{IncorrectType}!Object {
        if (self.kind() != .start_object) return error.IncorrectType;

        return .{ .doc = self.doc, .start_idx = self.idx };
    }
    pub inline fn nextSiblingIdx(self: Element) usize {
        return switch (self.kind()) {
            .start_array, .start_object => @intCast(self.doc.tape[self.idx] & 0xFFFF_FFFF),
            .int64, .uint64, .double => self.idx + 2,
            else => self.idx + 1,
        };
    }
};

pub const Array = struct {
    doc: *const Document,
    start_idx: usize,
    pub inline fn count(self: Array) u32 {
        return @intCast((self.doc.tape[self.start_idx] >> 32) & 0xFF_FFFF);
    }
    pub inline fn endIdx(self: Array) usize {
        return @intCast(self.doc.tape[self.start_idx] & 0xFFFF_FFFF);
    }

    pub inline fn iterator(self: Array) Iterator {
        return .{
            .doc = self.doc,
            .cur = self.start_idx + 1,
            .end = self.endIdx() - 1,
        };
    }

    pub const Iterator = struct {
        doc: *const Document,
        cur: usize,
        end: usize,
        pub inline fn next(self: *Iterator) ?Element {
            if (self.cur >= self.end) return null;

            const elem = Element{ .doc = self.doc, .idx = self.cur };

            self.cur = elem.nextSiblingIdx();

            return elem;
        }
    };
};

pub const Object = struct {
    doc: *const Document,
    start_idx: usize,
    pub inline fn count(self: Object) u32 {
        return @intCast((self.doc.tape[self.start_idx] >> 32) & 0xFF_FFFF);
    }
    pub inline fn endIdx(self: Object) usize {
        return @intCast(self.doc.tape[self.start_idx] & 0xFFFF_FFFF);
    }
    pub fn atKey(self: Object, key: []const u8) ?Element {
        var it = self.iterator();

        while (it.next()) |kv| {
            if (std.mem.eql(u8, kv.key, key)) return kv.value;
        }

        return null;
    }

    pub inline fn iterator(self: Object) Iterator {
        return .{
            .doc = self.doc,
            .cur = self.start_idx + 1,
            .end = self.endIdx() - 1,
        };
    }

    pub const KeyValue = struct {
        key: []const u8,
        value: Element,
    };
    pub const Iterator = struct {
        doc: *const Document,
        cur: usize,
        end: usize,
        pub inline fn next(self: *Iterator) ?KeyValue {
            if (self.cur >= self.end) return null;

            const key_elem = Element{ .doc = self.doc, .idx = self.cur };
            const key_str = self.doc.readString(@intCast(key_elem.payload()));
            const val_elem = Element{ .doc = self.doc, .idx = self.cur + 1 };

            self.cur = val_elem.nextSiblingIdx();

            return .{ .key = key_str, .value = val_elem };
        }
    };
};

pub const Document = struct {
    tape: []const u64,
    string_buf: []const u8,
    pub inline fn root(self: *const Document) Element {
        return .{ .doc = self, .idx = 1 };
    }
    pub inline fn readString(self: *const Document, offset: u32) []const u8 {
        const p = self.string_buf.ptr + offset;
        const len = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast(p)).*);

        return (p + 4)[0..len];
    }
};

pub const Parser = struct {
    allocator: std.mem.Allocator,
    max_depth: usize = 1024,
    structural_indices: []u32 = &.{},
    tape: []u64 = &.{},
    string_buf: []u8 = &.{},
    is_array: []bool = &.{},
    open_containers: []OpenContainer = &.{},
    tape_len: usize = 0,
    string_len: usize = 0,
    pub fn init(allocator: std.mem.Allocator) Parser {
        return .{ .allocator = allocator };
    }
    pub fn deinit(self: *Parser) void {
        if (self.structural_indices.len > 0) self.allocator.free(self.structural_indices);
        if (self.tape.len > 0) self.allocator.free(self.tape);
        if (self.string_buf.len > 0) self.allocator.free(self.string_buf);
        if (self.is_array.len > 0) self.allocator.free(self.is_array);
        if (self.open_containers.len > 0) self.allocator.free(self.open_containers);

        self.* = .{ .allocator = self.allocator };
    }
    fn ensureCapacity(self: *Parser, input_len: usize) error{OutOfMemory}!void {
        const needed_idx = input_len + 64 + 8;

        if (self.structural_indices.len < needed_idx) {
            if (self.structural_indices.len > 0) self.allocator.free(self.structural_indices);

            self.structural_indices = try self.allocator.alloc(u32, needed_idx);
        }

        // Worst case tape length <= input_len + 8 (single byte numbers separated by commas: "1,1" is 3 chars -> 4 words)
        // Wait: "1,1" = 3 chars, 2 numbers * 2 words + 2 container words = 6 words (~2*len). Use input_len * 2 + 16?
        // Actually even better: size after stage1 to `n_structurals * 2 + 8`!
        if (self.is_array.len < self.max_depth + 2) {
            if (self.is_array.len > 0) self.allocator.free(self.is_array);

            self.is_array = try self.allocator.alloc(bool, self.max_depth + 2);
        }

        if (self.open_containers.len < self.max_depth + 2) {
            if (self.open_containers.len > 0) self.allocator.free(self.open_containers);

            self.open_containers = try self.allocator.alloc(OpenContainer, self.max_depth + 2);
        }
    }

    fn ensureStage2Capacity(self: *Parser, input_len: usize, n_structurals: usize) error{OutOfMemory}!void {
        // Max tape entries: each structural token produces at most 2 tape words (number), plus 2 root entries
        const needed_tape = n_structurals * 2 + 8;

        if (self.tape.len < needed_tape) {
            if (self.tape.len > 0) self.allocator.free(self.tape);

            self.tape = try self.allocator.alloc(u64, needed_tape);
        }

        // Max string_buf: each string adds at most 5 overhead bytes (4-byte len + NUL) while consuming at least 2 quote bytes,
        // and structural count bounds total strings (<= n_structurals).
        const needed_str = input_len + n_structurals * 4 + 128;

        if (self.string_buf.len < needed_str) {
            if (self.string_buf.len > 0) self.allocator.free(self.string_buf);

            self.string_buf = try self.allocator.alloc(u8, needed_str);
        }
    }
    pub fn parsePadded(self: *Parser, padded: PaddedBuffer) ParseError!Document {
        return self.parseInternal(padded.data[0..padded.len], true);
    }

    pub fn parseUnpadded(self: *Parser, input: []const u8) ParseError!Document {
        return self.parseInternal(input, false);
    }
    fn parseInternal(self: *Parser, raw_input: []const u8, comptime padded: bool) ParseError!Document {
        const input = if (raw_input.len >= 3 and raw_input[0] == 0xEF and raw_input[1] == 0xBB and raw_input[2] == 0xBF)
            raw_input[3..]
        else
            raw_input;

        try self.ensureCapacity(input.len);

        const n_structurals = try stage1.Indexer(.{}).indexUnpadded(input, self.structural_indices.ptr);

        try self.ensureStage2Capacity(input.len, n_structurals);

        if (padded) {
            try self.walkDocument(true, input, n_structurals);
        } else {
            try self.walkDocument(false, input, n_structurals);
        }

        return .{
            .tape = self.tape[0..self.tape_len],
            .string_buf = self.string_buf[0..self.string_len],
        };
    }

    inline fn appendTape(tape_ptr: *[*]u64, val: u64, tag: TapeType) void {
        tape_ptr.*[0] = (val & 0x00FF_FFFF_FFFF_FFFF) | (@as(u64, @intFromEnum(tag)) << 56);
        tape_ptr.* += 1;
    }

    inline fn appendTape2(tape_ptr: *[*]u64, tag: TapeType, word2: u64) void {
        tape_ptr.*[0] = @as(u64, @intFromEnum(tag)) << 56;
        tape_ptr.*[1] = word2;
        tape_ptr.* += 2;
    }

    inline fn writeTapeAt(tape_base: [*]u64, index: usize, val: u64, tag: TapeType) void {
        tape_base[index] = (val & 0x00FF_FFFF_FFFF_FFFF) | (@as(u64, @intFromEnum(tag)) << 56);
    }

    inline fn visitString(
        comptime padded: bool,
        src_quote: [*]const u8,
        buf_end: [*]const u8,
        tape_ptr: *[*]u64,
        str_base: [*]u8,
        str_loc: *[*]u8,
    ) ParseError!void {
        const offset: u64 = @intFromPtr(str_loc.*) - @intFromPtr(str_base);
        const dst_start = str_loc.* + 4;

        const dst_end = if (padded)
            string.parseStringPadded(src_quote + 1, dst_start) catch |err| return mapStringErr(err)
        else
            string.parseStringSafe(src_quote + 1, dst_start, buf_end) catch |err| return mapStringErr(err);

        const len: u32 = @intCast(@intFromPtr(dst_end) - @intFromPtr(dst_start));

        @as(*align(1) u32, @ptrCast(str_loc.*)).* = std.mem.nativeToLittle(u32, len);

        dst_end[0] = 0;
        str_loc.* = dst_end + 1;

        appendTape(tape_ptr, offset, .string);
    }

    fn mapStringErr(err: string.StringError) ParseError {
        return switch (err) {
            error.InvalidUnicodeEscape => error.InvalidUnicodeEscape,
            error.InvalidEscape, error.UnescapedControlChar => error.StringError,
            error.UnexpectedEndOfInput => error.Incomplete,
        };
    }

    inline fn visitNumber(
        comptime padded: bool,
        src: [*]const u8,
        next_off: usize,
        input_len: usize,
        buf_ptr: [*]const u8,
        tape_ptr: *[*]u64,
    ) ParseError!void {
        const val = if (padded or next_off + 64 <= input_len)
            number.parseNumber(src) catch |err| return mapNumberErr(err)

        else blk: {
            const src_off = @intFromPtr(src) - @intFromPtr(buf_ptr);
            const rem = input_len - src_off;

            if (rem <= 128) {
                var scratch: [128]u8 = @splat(' ');

                @memcpy(scratch[0..rem], src[0..rem]);

                break :blk number.parseNumber(&scratch) catch |err| return mapNumberErr(err);
            }

            const slice_len = @min(rem, (next_off - src_off) + 1);
            var scratch: [128]u8 = @splat(' ');
            const copy_len = @min(slice_len, 128);

            @memcpy(scratch[0..copy_len], src[0..copy_len]);

            break :blk number.parseNumber(&scratch) catch |err| return mapNumberErr(err);
        };

        switch (val) {
            .signed => |v| appendTape2(tape_ptr, .int64, @bitCast(v)),
            .unsigned => |v| appendTape2(tape_ptr, .uint64, v),
            .double => |v| appendTape2(tape_ptr, .double, @bitCast(v)),
        }
    }

    fn mapNumberErr(err: number.NumberError) ParseError {
        return switch (err) {
            error.BigIntOverflow => error.BigIntError,
            error.InvalidNumber, error.IncorrectType => error.NumberError,
        };
    }

    inline fn isValidTrue(comptime padded: bool, src: [*]const u8, rem: usize) bool {
        if (!padded and rem < 4) return false;
        if (!padded and rem == 4) return std.mem.eql(u8, src[0..4], "true");

        const w = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast(src)).*);
        const expected = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast("true".ptr)).*);

        return w == expected and number.is_structural_or_whitespace[src[4]];
    }

    inline fn isValidFalse(comptime padded: bool, src: [*]const u8, rem: usize) bool {
        if (!padded and rem < 5) return false;
        if (!padded and rem == 5) return std.mem.eql(u8, src[0..5], "false");

        const w = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast(src + 1)).*);
        const expected = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast("alse".ptr)).*);

        return w == expected and number.is_structural_or_whitespace[src[5]];
    }

    inline fn isValidNull(comptime padded: bool, src: [*]const u8, rem: usize) bool {
        if (!padded and rem < 4) return false;
        if (!padded and rem == 4) return std.mem.eql(u8, src[0..4], "null");

        const w = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast(src)).*);
        const expected = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast("null".ptr)).*);

        return w == expected and number.is_structural_or_whitespace[src[4]];
    }
    fn walkDocument(self: *Parser, comptime padded: bool, input: []const u8, n_structurals: usize) ParseError!void {
        if (n_structurals == 0) return error.Empty;

        const buf = input.ptr;
        const buf_end = buf + input.len;
        const indices = self.structural_indices.ptr;
        const tape_base = self.tape.ptr;
        const str_base = self.string_buf.ptr;
        const open_containers = self.open_containers.ptr;
        const is_array = self.is_array.ptr;
        const max_depth = self.max_depth;
        var tape_ptr = tape_base + 1; // reserve tape[0] for root
        var str_loc = str_base;
        var pos: usize = 0;
        var depth: usize = 0;

        const State = enum {
            root,
            object_begin,
            object_field,
            object_continue,
            array_begin,
            array_value,
            array_continue,
            scope_end,
            document_end,
        };

        state: switch (State.root) {
            .root => {
                const idx = indices[pos];
                pos += 1;
                const ch = buf[idx];
                const last_ch = buf[indices[n_structurals - 1]];

                switch (ch) {
                    '{' => {
                        if (last_ch != '}') return error.TapeError;

                        if (pos < n_structurals and buf[indices[pos]] == '}') {
                            pos += 1;

                            const start_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);

                            appendTape(&tape_ptr, start_i + 2, .start_object);
                            appendTape(&tape_ptr, start_i, .end_object);

                            continue :state .document_end;
                        }

                        continue :state .object_begin;
                    },
                    '[' => {
                        if (last_ch != ']') return error.TapeError;

                        if (pos < n_structurals and buf[indices[pos]] == ']') {
                            pos += 1;

                            const start_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);

                            appendTape(&tape_ptr, start_i + 2, .start_array);
                            appendTape(&tape_ptr, start_i, .end_array);

                            continue :state .document_end;
                        }

                        continue :state .array_begin;
                    },
                    '"' => {
                        try visitString(padded, buf + idx, buf_end, &tape_ptr, str_base, &str_loc);

                        continue :state .document_end;
                    },
                    't' => {
                        if (!isValidTrue(padded, buf + idx, input.len - idx)) return error.AtomError;

                        appendTape(&tape_ptr, 0, .bool_true);

                        continue :state .document_end;
                    },
                    'f' => {
                        if (!isValidFalse(padded, buf + idx, input.len - idx)) return error.AtomError;

                        appendTape(&tape_ptr, 0, .bool_false);

                        continue :state .document_end;
                    },
                    'n' => {
                        if (!isValidNull(padded, buf + idx, input.len - idx)) return error.AtomError;

                        appendTape(&tape_ptr, 0, .null_value);

                        continue :state .document_end;
                    },
                    '-', '0'...'9' => {
                        // Root number: copy to space-padded stack buffer so trailing `\0` or unpadded tail is clean
                        const next_off: usize = if (pos < n_structurals) indices[pos] else input.len;
                        const slice_len = @min(input.len - idx, next_off - idx);
                        var scratch: [128]u8 = @splat(' ');

                        if (slice_len <= 128) {
                            @memcpy(scratch[0..slice_len], (buf + idx)[0..slice_len]);

                            try visitNumber(true, &scratch, 128, 128, &scratch, &tape_ptr);
                        } else {
                            // Long root number (>128 chars): fallback to parseFloat via slice
                            const d = std.fmt.parseFloat(f64, input[idx .. idx + slice_len]) catch return error.NumberError;

                            if (!std.math.isFinite(d)) return error.NumberError;

                            appendTape2(&tape_ptr, .double, @bitCast(d));
                        }

                        continue :state .document_end;
                    },
                    else => return error.TapeError,
                }
            },
            .object_begin => {
                depth += 1;

                if (depth >= max_depth) return error.DepthLimitExceeded;

                is_array[depth] = false;

                const start_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);
                open_containers[depth] = .{ .tape_index = start_i, .count = 0 };
                tape_ptr += 1;

                if (pos >= n_structurals) return error.Incomplete;

                const kidx = indices[pos];

                pos += 1;

                if (buf[kidx] != '"') return error.TapeError;

                open_containers[depth].count += 1;

                try visitString(padded, buf + kidx, buf_end, &tape_ptr, str_base, &str_loc);

                continue :state .object_field;
            },
            .object_field => {
                if (pos >= n_structurals) return error.Incomplete;
                if (buf[indices[pos]] != ':') return error.TapeError;

                pos += 1;

                if (pos >= n_structurals) return error.Incomplete;

                const vidx = indices[pos];
                pos += 1;

                const ch = buf[vidx];

                switch (ch) {
                    '{' => {
                        if (pos < n_structurals and buf[indices[pos]] == '}') {
                            pos += 1;

                            const start_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);

                            appendTape(&tape_ptr, start_i + 2, .start_object);
                            appendTape(&tape_ptr, start_i, .end_object);

                            continue :state .object_continue;
                        }

                        continue :state .object_begin;
                    },
                    '[' => {
                        if (pos < n_structurals and buf[indices[pos]] == ']') {
                            pos += 1;

                            const start_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);

                            appendTape(&tape_ptr, start_i + 2, .start_array);
                            appendTape(&tape_ptr, start_i, .end_array);

                            continue :state .object_continue;
                        }

                        continue :state .array_begin;
                    },
                    '"' => {
                        try visitString(padded, buf + vidx, buf_end, &tape_ptr, str_base, &str_loc);

                        continue :state .object_continue;
                    },
                    't' => {
                        if (!isValidTrue(padded, buf + vidx, input.len - vidx)) return error.AtomError;

                        appendTape(&tape_ptr, 0, .bool_true);

                        continue :state .object_continue;
                    },
                    'f' => {
                        if (!isValidFalse(padded, buf + vidx, input.len - vidx)) return error.AtomError;

                        appendTape(&tape_ptr, 0, .bool_false);

                        continue :state .object_continue;
                    },
                    'n' => {
                        if (!isValidNull(padded, buf + vidx, input.len - vidx)) return error.AtomError;

                        appendTape(&tape_ptr, 0, .null_value);

                        continue :state .object_continue;
                    },
                    '-', '0'...'9' => {
                        const next_off: usize = indices[pos];

                        try visitNumber(padded, buf + vidx, next_off, input.len, buf, &tape_ptr);

                        continue :state .object_continue;
                    },
                    else => return error.TapeError,
                }
            },
            .object_continue => {
                if (pos >= n_structurals) return error.Incomplete;

                const c = buf[indices[pos]];

                pos += 1;

                switch (c) {
                    ',' => {
                        open_containers[depth].count += 1;

                        if (pos >= n_structurals) return error.Incomplete;

                        const kidx = indices[pos];
                        pos += 1;

                        if (buf[kidx] != '"') return error.TapeError;
                        try visitString(padded, buf + kidx, buf_end, &tape_ptr, str_base, &str_loc);

                        continue :state .object_field;
                    },
                    '}' => {
                        const oc = open_containers[depth];
                        const end_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);

                        appendTape(&tape_ptr, oc.tape_index, .end_object);

                        const capped_cnt: u64 = @min(oc.count, 0xFF_FFFF);

                        writeTapeAt(tape_base, oc.tape_index, (capped_cnt << 32) | (end_i + 1), .start_object);

                        continue :state .scope_end;
                    },
                    else => return error.TapeError,
                }
            },
            .array_begin => {
                depth += 1;

                if (depth >= max_depth) return error.DepthLimitExceeded;

                is_array[depth] = true;

                const start_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);
                open_containers[depth] = .{ .tape_index = start_i, .count = 0 };
                tape_ptr += 1;
                open_containers[depth].count += 1;

                continue :state .array_value;
            },
            .array_value => {
                if (pos >= n_structurals) return error.Incomplete;

                const vidx = indices[pos];
                pos += 1;

                const ch = buf[vidx];

                switch (ch) {
                    '{' => {
                        if (pos < n_structurals and buf[indices[pos]] == '}') {
                            pos += 1;

                            const start_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);

                            appendTape(&tape_ptr, start_i + 2, .start_object);
                            appendTape(&tape_ptr, start_i, .end_object);

                            continue :state .array_continue;
                        }

                        continue :state .object_begin;
                    },
                    '[' => {
                        if (pos < n_structurals and buf[indices[pos]] == ']') {
                            pos += 1;

                            const start_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);

                            appendTape(&tape_ptr, start_i + 2, .start_array);
                            appendTape(&tape_ptr, start_i, .end_array);

                            continue :state .array_continue;
                        }

                        continue :state .array_begin;
                    },
                    '"' => {
                        try visitString(padded, buf + vidx, buf_end, &tape_ptr, str_base, &str_loc);

                        continue :state .array_continue;
                    },
                    't' => {
                        if (!isValidTrue(padded, buf + vidx, input.len - vidx)) return error.AtomError;

                        appendTape(&tape_ptr, 0, .bool_true);

                        continue :state .array_continue;
                    },
                    'f' => {
                        if (!isValidFalse(padded, buf + vidx, input.len - vidx)) return error.AtomError;

                        appendTape(&tape_ptr, 0, .bool_false);

                        continue :state .array_continue;
                    },
                    'n' => {
                        if (!isValidNull(padded, buf + vidx, input.len - vidx)) return error.AtomError;

                        appendTape(&tape_ptr, 0, .null_value);

                        continue :state .array_continue;
                    },
                    '-', '0'...'9' => {
                        const next_off: usize = indices[pos];

                        try visitNumber(padded, buf + vidx, next_off, input.len, buf, &tape_ptr);

                        continue :state .array_continue;
                    },
                    else => return error.TapeError,
                }
            },
            .array_continue => {
                if (pos >= n_structurals) return error.Incomplete;

                const c = buf[indices[pos]];

                pos += 1;

                switch (c) {
                    ',' => {
                        open_containers[depth].count += 1;

                        continue :state .array_value;
                    },
                    ']' => {
                        const oc = open_containers[depth];
                        const end_i: u32 = @intCast((@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8);

                        appendTape(&tape_ptr, oc.tape_index, .end_array);

                        const capped_cnt: u64 = @min(oc.count, 0xFF_FFFF);

                        writeTapeAt(tape_base, oc.tape_index, (capped_cnt << 32) | (end_i + 1), .start_array);

                        continue :state .scope_end;
                    },
                    else => return error.TapeError,
                }
            },
            .scope_end => {
                depth -= 1;

                if (depth == 0) continue :state .document_end;
                if (is_array[depth]) continue :state .array_continue;

                continue :state .object_continue;
            },
            .document_end => {
                if (pos != n_structurals) return error.TrailingContent;

                const end_i: usize = (@intFromPtr(tape_ptr) - @intFromPtr(tape_base)) / 8;

                appendTape(&tape_ptr, 0, .root);
                writeTapeAt(tape_base, 0, end_i + 1, .root);

                self.tape_len = end_i + 1;
                self.string_len = @intFromPtr(str_loc) - @intFromPtr(str_base);
            },
        }
    }
};
