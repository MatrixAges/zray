const std = @import("std");
const stage1 = @import("stage1.zig");
const number = @import("number.zig");
const string = @import("string.zig");
const tape_dom = @import("tape_dom.zig");
pub const PaddedBuffer = tape_dom.PaddedBuffer;

pub const OnDemandError = stage1.Stage1Error || error{
    TapeError,
    NumberError,
    IncorrectType,
    StringError,
    InvalidUnicodeEscape,
    AtomError,
    Incomplete,
    NoSuchField,
    OutOfMemory,
};

const skip_depth_delta: [256]i8 = blk: {
    var t: [256]i8 = @splat(0);
    t['['] = 1;
    t['{'] = 1;
    t[']'] = -1;
    t['}'] = -1;

    break :blk t;
};

const ValueClass = enum(u8) {
    scalar = 0,
    container = 1,
    invalid = 2,
};

const value_start_class: [256]ValueClass = blk: {
    var t: [256]ValueClass = @splat(.scalar);
    t[','] = .invalid;
    t[':'] = .invalid;
    t[']'] = .invalid;
    t['}'] = .invalid;
    t['['] = .container;
    t['{'] = .container;

    break :blk t;
};

pub const Parser = struct {
    allocator: std.mem.Allocator,
    structural_indices: []u32 = &.{},
    string_buf: []u8 = &.{},
    n_structurals: usize = 0,
    pub fn init(allocator: std.mem.Allocator) Parser {
        return .{ .allocator = allocator };
    }
    pub fn deinit(self: *Parser) void {
        if (self.structural_indices.len > 0) self.allocator.free(self.structural_indices);
        if (self.string_buf.len > 0) self.allocator.free(self.string_buf);

        self.* = .{ .allocator = self.allocator };
    }
    fn ensureBuffers(self: *Parser, input_len: usize) error{OutOfMemory}!void {
        const needed_idx = input_len + 64 + 8;

        if (self.structural_indices.len < needed_idx) {
            if (self.structural_indices.len > 0) self.allocator.free(self.structural_indices);

            self.structural_indices = try self.allocator.alloc(u32, needed_idx);
        }

        const needed_str = input_len + 64;

        if (self.string_buf.len < needed_str) {
            if (self.string_buf.len > 0) self.allocator.free(self.string_buf);

            self.string_buf = try self.allocator.alloc(u8, needed_str);
        }
    }
    pub fn iteratePadded(self: *Parser, padded: PaddedBuffer) OnDemandError!Document {
        return self.iterateInternal(padded.data[0..padded.len], true);
    }

    pub fn iterate(self: *Parser, input: []const u8) OnDemandError!Document {
        return self.iterateInternal(input, false);
    }
    fn iterateInternal(self: *Parser, raw_input: []const u8, comptime padded: bool) OnDemandError!Document {
        const input = if (raw_input.len >= 3 and raw_input[0] == 0xEF and raw_input[1] == 0xBB and raw_input[2] == 0xBF)
            raw_input[3..]
        else
            raw_input;

        try self.ensureBuffers(input.len);

        self.n_structurals = try stage1.Indexer(.{}).indexUnpadded(input, self.structural_indices.ptr);

        return .{
            .it = .{
                .buf = input.ptr,
                .len = input.len,
                .indices = self.structural_indices.ptr,
                .n_structurals = self.n_structurals,
                .pos = 0,
                .depth = 1,
                .string_base = self.string_buf.ptr,
                .string_loc = self.string_buf.ptr,
                .padded = padded,
            },
        };
    }
};

pub const JsonIterator = struct {
    buf: [*]const u8,
    len: usize,
    indices: [*]const u32,
    n_structurals: usize,
    pos: usize,
    depth: u32,
    string_base: [*]u8,
    string_loc: [*]u8,
    padded: bool,
    pub inline fn atEnd(self: *const JsonIterator) bool {
        return self.pos >= self.n_structurals;
    }
    pub inline fn currentChar(self: *const JsonIterator) u8 {
        return self.buf[self.indices[self.pos]];
    }
    pub inline fn currentPtr(self: *const JsonIterator) [*]const u8 {
        return self.buf + self.indices[self.pos];
    }
    pub inline fn currentOffset(self: *const JsonIterator) usize {
        return self.indices[self.pos];
    }
    pub inline fn advance(self: *JsonIterator) [*]const u8 {
        const ptr = self.buf + self.indices[self.pos];

        self.pos += 1;

        return ptr;
    }
    pub inline fn skipRest(self: *JsonIterator, parent_depth: u32) OnDemandError!void {
        var pos = self.pos;
        const end = self.n_structurals;
        const json = self.buf;
        const indices = self.indices;
        var depth: i32 = @intCast(self.depth);
        const target: i32 = @intCast(parent_depth);

        while (pos < end) {
            const c = json[indices[pos]];
            pos += 1;
            depth += skip_depth_delta[c];

            if (depth <= target) {
                self.pos = pos;
                self.depth = @intCast(depth);

                return;
            }
        }

        self.pos = pos;
        self.depth = if (depth < 0) 0 else @intCast(depth);

        return error.Incomplete;
    }
    pub inline fn skipValue(self: *JsonIterator, parent_depth: u32) OnDemandError!void {
        if (self.pos >= self.n_structurals) return error.Incomplete;

        const c = self.buf[self.indices[self.pos]];

        self.pos += 1;

        switch (value_start_class[c]) {
            .scalar => {
                self.depth -= 1;

                return;
            },
            .invalid => return error.TapeError,
            .container => return self.skipRest(parent_depth),
        }
    }
    pub fn skipChild(self: *JsonIterator, parent_depth: u32) OnDemandError!void {
        if (self.depth <= parent_depth) return;
        if (self.pos >= self.n_structurals) return error.Incomplete;

        const current = self.buf[self.indices[self.pos]];

        self.pos += 1;

        switch (current) {
            '[', '{', ':' => {},
            ',' => {},
            ']', '}' => {
                self.depth -= 1;

                if (self.depth <= parent_depth) return;
                if (self.pos >= self.n_structurals) return error.Incomplete;
            },
            '"' => {
                if (self.pos < self.n_structurals and self.buf[self.indices[self.pos]] == ':') {
                    // Key token inside an object
                    self.pos += 1;
                } else {
                    self.depth -= 1;

                    if (self.depth <= parent_depth) return;
                }
            },
            else => {
                self.depth -= 1;

                if (self.depth <= parent_depth) return;
            },
        }

        return self.skipRest(parent_depth);
    }
    pub inline fn rawKeyEquals(self: *JsonIterator, key_offset: usize, target: []const u8) OnDemandError!bool {
        const start = key_offset + 1;

        if (start + target.len < self.len and
            self.buf[start + target.len] == '"' and
            std.mem.eql(u8, (self.buf + start)[0..target.len], target))

        {
            return true;
        }

        // Check if there's an escape in this key string
        const upper = if (self.pos + 1 < self.n_structurals) self.indices[self.pos + 1] else self.len;

        if (string.hasBackslashBounded(self.buf + start, upper - start)) {
            const s = try self.readStringAt(key_offset);

            return std.mem.eql(u8, s, target);
        }

        return false;
    }
    pub inline fn readStringAt(self: *JsonIterator, quote_offset: usize) OnDemandError![]const u8 {
        const start = quote_offset + 1;

        if (self.padded) {
            const scan = string.findQuoteOrBackslashPadded(self.buf + start);

            if (!scan.has_backslash) {
                return (self.buf + start)[0..scan.len];
            }

            const dst = self.string_loc;
            const end_ptr = string.parseStringPadded(self.buf + start, dst) catch |err| return mapStrErr(err);
            const out_len = @intFromPtr(end_ptr) - @intFromPtr(dst);

            self.string_loc = end_ptr;

            return dst[0..out_len];
        } else {
            var pos = start;

            while (pos + 32 <= self.len) {
                const bq = string.BackslashAndQuote.find32(self.buf + pos);

                if (bq.hasQuoteFirst()) {
                    return (self.buf + start)[0 .. (pos - start) + bq.quoteIndex()];
                }

                if (bq.hasBackslash()) break;

                pos += 32;
            }

            while (pos < self.len) : (pos += 1) {
                if (self.buf[pos] == '"') return self.buf[start..pos];
                if (self.buf[pos] == '\\') break;
            }

            if (pos >= self.len) return error.Incomplete;

            const dst = self.string_loc;
            const end_ptr = string.parseStringSafe(self.buf + start, dst, self.buf + self.len) catch |err| return mapStrErr(err);
            const out_len = @intFromPtr(end_ptr) - @intFromPtr(dst);

            self.string_loc = end_ptr;

            return dst[0..out_len];
        }
    }

    fn mapStrErr(err: string.StringError) OnDemandError {
        return switch (err) {
            error.InvalidUnicodeEscape => error.InvalidUnicodeEscape,
            error.InvalidEscape, error.UnescapedControlChar => error.StringError,
            error.UnexpectedEndOfInput => error.Incomplete,
        };
    }

    pub inline fn readNumber(self: *JsonIterator, offset: usize) OnDemandError!number.NumberValue {
        const src = self.buf + offset;

        if (self.padded or (self.pos < self.n_structurals and self.indices[self.pos] + 64 <= self.len)) {
            return number.parseNumber(src) catch |err| return switch (err) {
                error.BigIntOverflow, error.InvalidNumber => error.NumberError,
                error.IncorrectType => error.IncorrectType,
            };
        }

        const slice_len = self.len - offset;
        var scratch: [128]u8 = @splat(' ');

        if (slice_len <= 128) {
            @memcpy(scratch[0..slice_len], src[0..slice_len]);

            return number.parseNumber(&scratch) catch |err| return switch (err) {
                error.BigIntOverflow, error.InvalidNumber => error.NumberError,
                error.IncorrectType => error.IncorrectType,
            };
        }

        const res = number.parseNumberSlice(self.buf[0..self.len], offset) catch |err| return switch (err) {
            error.BigIntOverflow, error.InvalidNumber => error.NumberError,
            error.IncorrectType => error.IncorrectType,
        };

        return res.value;
    }
    pub inline fn readUint64At(self: *JsonIterator, offset: usize) OnDemandError!u64 {
        const src = self.buf + offset;

        if (self.padded or (self.pos < self.n_structurals and self.indices[self.pos] + 64 <= self.len)) {
            return number.parseUint64(src) catch |err| return switch (err) {
                error.IncorrectType, error.BigIntOverflow => error.IncorrectType,
                error.InvalidNumber => error.NumberError,
            };
        }

        const rem = self.len - offset;
        var scratch: [128]u8 = @splat(' ');
        const copy_len = @min(rem, 128);

        @memcpy(scratch[0..copy_len], src[0..copy_len]);

        return number.parseUint64(&scratch) catch |err| return switch (err) {
            error.IncorrectType, error.BigIntOverflow => error.IncorrectType,
            error.InvalidNumber => error.NumberError,
        };
    }

    pub inline fn readInt64At(self: *JsonIterator, offset: usize) OnDemandError!i64 {
        const src = self.buf + offset;

        if (self.padded or (self.pos < self.n_structurals and self.indices[self.pos] + 64 <= self.len)) {
            return number.parseInt64(src) catch |err| return switch (err) {
                error.IncorrectType, error.BigIntOverflow => error.IncorrectType,
                error.InvalidNumber => error.NumberError,
            };
        }

        const rem = self.len - offset;
        var scratch: [128]u8 = @splat(' ');
        const copy_len = @min(rem, 128);

        @memcpy(scratch[0..copy_len], src[0..copy_len]);

        return number.parseInt64(&scratch) catch |err| return switch (err) {
            error.IncorrectType, error.BigIntOverflow => error.IncorrectType,
            error.InvalidNumber => error.NumberError,
        };
    }

    pub inline fn readDoubleAt(self: *JsonIterator, offset: usize) OnDemandError!f64 {
        const src = self.buf + offset;

        if (self.padded or (self.pos < self.n_structurals and self.indices[self.pos] + 64 <= self.len)) {
            return number.parseDouble(src) catch |err| return switch (err) {
                error.IncorrectType => error.IncorrectType,
                error.InvalidNumber, error.BigIntOverflow => error.NumberError,
            };
        }

        const res = number.parseF64Slice(self.buf[0..self.len], offset) catch |err| return switch (err) {
            error.IncorrectType => error.IncorrectType,
            error.InvalidNumber, error.BigIntOverflow => error.NumberError,
        };

        return res.value;
    }
    pub inline fn readBoolAt(self: *JsonIterator, offset: usize) OnDemandError!bool {
        const src = self.buf + offset;
        const rem = self.len - offset;

        if (src[0] == 't') {
            if (self.padded or rem > 4) {
                const w = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast(src)).*);
                const expected = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast("true".ptr)).*);

                if (w == expected and number.is_structural_or_whitespace[src[4]]) return true;
            } else if (rem == 4 and std.mem.eql(u8, src[0..4], "true")) {
                return true;
            }

            return error.AtomError;
        } else if (src[0] == 'f') {
            if (self.padded or rem > 5) {
                const w = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast(src + 1)).*);
                const expected = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast("alse".ptr)).*);

                if (w == expected and number.is_structural_or_whitespace[src[5]]) return false;
            } else if (rem == 5 and std.mem.eql(u8, src[0..5], "false")) {
                return false;
            }

            return error.AtomError;
        }

        return error.IncorrectType;
    }
    pub inline fn isNullAt(self: *JsonIterator, offset: usize) bool {
        const src = self.buf + offset;

        if (src[0] != 'n') return false;

        const rem = self.len - offset;

        if (self.padded or rem > 4) {
            const w = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast(src)).*);
            const expected = std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast("null".ptr)).*);

            return w == expected and number.is_structural_or_whitespace[src[4]];
        }

        return rem == 4 and std.mem.eql(u8, src[0..4], "null");
    }
};

pub const JsonType = enum {
    array,
    object,
    number,
    string,
    boolean,
    null,
};

pub const Document = struct {
    it: JsonIterator,
    pub inline fn getValue(self: *Document) Value {
        return .{ .it = &self.it };
    }
    pub inline fn getObject(self: *Document) OnDemandError!Object {
        return (self.getValue()).getObject();
    }

    pub inline fn getArray(self: *Document) OnDemandError!Array {
        return (self.getValue()).getArray();
    }
    pub inline fn findField(self: *Document, key: []const u8) OnDemandError!Value {
        var obj = try self.getObject();

        return (try obj.findField(key)) orelse error.NoSuchField;
    }
    pub inline fn findFieldUnordered(self: *Document, key: []const u8) OnDemandError!Value {
        var obj = try self.getObject();

        return (try obj.findFieldUnordered(key)) orelse error.NoSuchField;
    }
    pub inline fn rootType(self: *Document) OnDemandError!JsonType {
        return (self.getValue()).peekType();
    }
};

pub const Value = struct {
    it: *JsonIterator,
    pub inline fn peekType(self: Value) OnDemandError!JsonType {
        if (self.it.atEnd()) return error.Incomplete;

        return switch (self.it.currentChar()) {
            '{' => .object,
            '[' => .array,
            '"' => .string,
            't', 'f' => .boolean,
            'n' => .null,
            '-', '0'...'9' => .number,
            else => error.TapeError,
        };
    }
    pub inline fn isNull(self: Value) OnDemandError!bool {
        if (self.it.atEnd()) return error.Incomplete;

        const off = self.it.currentOffset();

        if (self.it.isNullAt(off)) {
            self.it.pos += 1;
            self.it.depth -= 1;

            return true;
        }

        return false;
    }

    pub inline fn getBool(self: Value) OnDemandError!bool {
        if (self.it.atEnd()) return error.Incomplete;

        const off = self.it.currentOffset();
        self.it.pos += 1;
        const v = try self.it.readBoolAt(off);

        self.it.depth -= 1;

        return v;
    }

    pub inline fn getUint64(self: Value) OnDemandError!u64 {
        if (self.it.atEnd()) return error.Incomplete;

        const off = self.it.currentOffset();
        self.it.pos += 1;
        const v = try self.it.readUint64At(off);

        self.it.depth -= 1;

        return v;
    }

    pub inline fn getInt64(self: Value) OnDemandError!i64 {
        if (self.it.atEnd()) return error.Incomplete;

        const off = self.it.currentOffset();
        self.it.pos += 1;

        const v = try self.it.readInt64At(off);

        self.it.depth -= 1;

        return v;
    }

    pub inline fn getDouble(self: Value) OnDemandError!f64 {
        if (self.it.atEnd()) return error.Incomplete;

        const off = self.it.currentOffset();
        self.it.pos += 1;
        const v = try self.it.readDoubleAt(off);

        self.it.depth -= 1;

        return v;
    }
    pub inline fn getString(self: Value) OnDemandError![]const u8 {
        if (self.it.atEnd()) return error.Incomplete;

        const off = self.it.currentOffset();

        if (self.it.buf[off] != '"') return error.IncorrectType;

        self.it.pos += 1;

        const s = try self.it.readStringAt(off);
        self.it.depth -= 1;

        return s;
    }
    pub inline fn getObject(self: Value) OnDemandError!Object {
        if (self.it.atEnd()) return error.Incomplete;
        if (self.it.currentChar() != '{') return error.IncorrectType;

        self.it.pos += 1;
        const obj_depth = self.it.depth;

        if (self.it.atEnd()) return error.Incomplete;

        if (self.it.currentChar() == '}') {
            self.it.pos += 1;
            self.it.depth -= 1;

            return .{
                .it = self.it,
                .obj_depth = obj_depth,
                .start_pos = self.it.pos,
                .first = false,
                .done = true,
                .is_empty = true,
            };
        }

        return .{
            .it = self.it,
            .obj_depth = obj_depth,
            .start_pos = self.it.pos,
            .first = true,
            .done = false,
            .is_empty = false,
        };
    }

    pub inline fn getArray(self: Value) OnDemandError!Array {
        if (self.it.atEnd()) return error.Incomplete;
        if (self.it.currentChar() != '[') return error.IncorrectType;

        self.it.pos += 1;
        const arr_depth = self.it.depth;

        if (self.it.atEnd()) return error.Incomplete;

        if (self.it.currentChar() == ']') {
            self.it.pos += 1;
            self.it.depth -= 1;

            return .{
                .it = self.it,
                .arr_depth = arr_depth,
                .first = false,
                .done = true,
            };
        }

        return .{
            .it = self.it,
            .arr_depth = arr_depth,
            .first = true,
            .done = false,
        };
    }

    pub inline fn findField(self: Value, key: []const u8) OnDemandError!Value {
        var obj = try self.getObject();

        return (try obj.findField(key)) orelse error.NoSuchField;
    }
    pub inline fn findFieldUnordered(self: Value, key: []const u8) OnDemandError!Value {
        var obj = try self.getObject();

        return (try obj.findFieldUnordered(key)) orelse error.NoSuchField;
    }
};

pub const Field = struct {
    key_offset: usize,
    value: Value,
    pub inline fn unescapedKey(self: Field) OnDemandError![]const u8 {
        return self.value.it.readStringAt(self.key_offset);
    }
    pub inline fn rawKeySlice(self: Field) []const u8 {
        const start = self.key_offset + 1;
        const scan = string.findQuoteOrBackslashPadded(self.value.it.buf + start);

        return (self.value.it.buf + start)[0..scan.len];
    }
};

pub const Object = struct {
    it: *JsonIterator,
    obj_depth: u32,
    start_pos: usize,
    first: bool,
    done: bool,
    is_empty: bool,
    pub inline fn nextField(self: *Object) OnDemandError!?Field {
        if (self.done) return null;

        if (self.it.depth > self.obj_depth) {
            try self.it.skipChild(self.obj_depth);
        }

        if (self.first) {
            self.first = false;
        } else {
            if (self.it.atEnd()) return error.Incomplete;

            const sep = self.it.currentChar();

            self.it.pos += 1;

            if (sep == '}') {
                self.it.depth -= 1;
                self.done = true;

                return null;
            }

            if (sep != ',') return error.TapeError;
        }

        if (self.it.atEnd()) return error.Incomplete;

        const key_off = self.it.currentOffset();

        if (self.it.buf[key_off] != '"') return error.TapeError;

        self.it.pos += 1;

        if (self.it.atEnd()) return error.Incomplete;
        if (self.it.currentChar() != ':') return error.TapeError;

        self.it.pos += 1;
        self.it.depth += 1;

        return .{
            .key_offset = key_off,
            .value = .{ .it = self.it },
        };
    }
    /// Forward scan for `key` (returns null if not found before `}`).
    pub inline fn findField(self: *Object, key: []const u8) OnDemandError!?Value {
        if (self.done) return null;

        if (self.it.depth > self.obj_depth) {
            try self.it.skipChild(self.obj_depth);
        }

        while (true) {
            if (self.first) {
                self.first = false;
            } else {
                if (self.it.atEnd()) return error.Incomplete;

                const sep = self.it.currentChar();

                self.it.pos += 1;

                if (sep == '}') {
                    self.it.depth -= 1;
                    self.done = true;

                    return null;
                }

                if (sep != ',') return error.TapeError;
            }

            if (self.it.atEnd()) return error.Incomplete;

            const key_off = self.it.currentOffset();

            if (self.it.buf[key_off] != '"') return error.TapeError;

            const matched = try self.it.rawKeyEquals(key_off, key);

            self.it.pos += 1;

            if (self.it.atEnd()) return error.Incomplete;
            if (self.it.currentChar() != ':') return error.TapeError;

            self.it.pos += 1;
            self.it.depth += 1;

            if (matched) {
                return .{ .it = self.it };
            }

            try self.it.skipValue(self.obj_depth);
        }
    }
    /// Out-of-order key lookup: searches forward from current position, then wraps around to `start_pos`.
    pub fn findFieldUnordered(self: *Object, key: []const u8) OnDemandError!?Value {
        if (self.is_empty) return null;

        if (self.done) {
            self.it.pos = self.start_pos;
            self.it.depth = self.obj_depth;
            self.first = true;
            self.done = false;
        } else if (self.it.depth > self.obj_depth) {
            try self.it.skipChild(self.obj_depth);
        }

        const search_start = self.it.pos;
        var wrapped = false;

        while (true) {
            if (self.first) {
                self.first = false;
            } else {
                if (self.it.atEnd()) return error.Incomplete;

                const sep = self.it.currentChar();

                self.it.pos += 1;

                if (sep == '}') {
                    if (wrapped or search_start == self.start_pos) {
                        self.it.depth -= 1;
                        self.done = true;

                        return null;
                    }

                    wrapped = true;
                    self.it.pos = self.start_pos;
                } else if (sep != ',') {
                    return error.TapeError;
                }
            }

            if (self.it.atEnd()) return error.Incomplete;

            const key_off = self.it.currentOffset();

            if (self.it.buf[key_off] != '"') return error.TapeError;

            const matched = try self.it.rawKeyEquals(key_off, key);

            self.it.pos += 1;

            if (self.it.atEnd()) return error.Incomplete;
            if (self.it.currentChar() != ':') return error.TapeError;

            self.it.pos += 1;
            self.it.depth += 1;

            if (matched) {
                return .{ .it = self.it };
            }

            try self.it.skipValue(self.obj_depth);

            if (wrapped and self.it.pos >= search_start) {
                return null;
            }
        }
    }
};

pub const Array = struct {
    it: *JsonIterator,
    arr_depth: u32,
    first: bool,
    done: bool,
    pub inline fn next(self: *Array) OnDemandError!?Value {
        if (self.done) return null;

        if (self.it.depth > self.arr_depth) {
            try self.it.skipChild(self.arr_depth);
        }

        if (self.first) {
            self.first = false;
            self.it.depth += 1;

            return .{ .it = self.it };
        }

        if (self.it.atEnd()) return error.Incomplete;

        const sep = self.it.currentChar();

        self.it.pos += 1;

        if (sep == ']') {
            self.it.depth -= 1;
            self.done = true;

            return null;
        }

        if (sep != ',') return error.TapeError;

        self.it.depth += 1;

        return .{ .it = self.it };
    }
};
