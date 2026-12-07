const std = @import("std");
pub const max_depth: usize = 128;

pub const Error = error{
    DepthLimitExceeded,
    InvalidJson,
    InvalidUnicodeEscape,
    OutOfMemory,
    UnexpectedEndOfInput,
    UnexpectedToken,
};

pub fn parseInto(
    comptime ValueType: type,
    comptime MemberType: type,
    allocator: std.mem.Allocator,
    input: []const u8,
) Error!ValueType {
    var parser: Parser = .{
        .allocator = allocator,
        .input = input,
        .pos = 0,
    };

    parser.skipWhitespace();

    if (parser.pos >= parser.input.len) return error.UnexpectedEndOfInput;

    const root = try parser.parseValue(ValueType, MemberType, 0);

    errdefer deinitValueInto(ValueType, allocator, root, input);
    parser.skipWhitespace();

    if (parser.pos < parser.input.len) return error.UnexpectedToken;

    return root;
}

pub fn deinitValueInto(
    comptime ValueType: type,
    allocator: std.mem.Allocator,
    value: ValueType,
    source: []const u8,
) void {
    switch (value) {
        .Null, .Bool, .Number => {},
        .String => |text| freeIfOwned(allocator, text, source),
        .Array => |items| {
            for (items) |item| deinitValueInto(ValueType, allocator, item, source);
            if (items.len != 0) allocator.free(items);
        },
        .Object => |members| {
            for (members) |member| {
                freeIfOwned(allocator, member.key, source);
                deinitValueInto(ValueType, allocator, member.value, source);
            }

            if (members.len != 0) allocator.free(members);
        },
    }
}

fn freeIfOwned(allocator: std.mem.Allocator, text: []const u8, source: []const u8) void {
    if (text.len == 0) return;

    if (source.len != 0) {
        const text_addr = @intFromPtr(text.ptr);
        const src_start = @intFromPtr(source.ptr);
        const src_end = src_start + source.len;

        if (text_addr >= src_start and text_addr <= src_end and text_addr + text.len <= src_end) {
            return;
        }
    }

    allocator.free(text);
}

const Parser = struct {
    allocator: std.mem.Allocator,
    input: []const u8,
    pos: usize,
    fn skipWhitespace(self: *Parser) void {
        while (self.pos < self.input.len) : (self.pos += 1) {
            switch (self.input[self.pos]) {
                ' ', '\t', '\r', '\n' => {},
                else => break,
            }
        }
    }
    fn parseValue(
        self: *Parser,
        comptime ValueType: type,
        comptime MemberType: type,
        depth: usize,
    ) Error!ValueType {
        self.skipWhitespace();

        if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;

        return switch (self.input[self.pos]) {
            'n' => {
                try self.expectLiteral("null");

                return .Null;
            },
            't' => {
                try self.expectLiteral("true");

                return .{ .Bool = true };
            },
            'f' => {
                try self.expectLiteral("false");

                return .{ .Bool = false };
            },
            '"' => .{ .String = try self.parseString() },
            '[' => self.parseArray(ValueType, MemberType, depth),
            '{' => self.parseObject(ValueType, MemberType, depth),
            '-', '0'...'9' => .{ .Number = try self.parseNumber() },
            else => error.UnexpectedToken,
        };
    }
    fn expectLiteral(self: *Parser, expected: []const u8) Error!void {
        if (self.pos + expected.len > self.input.len) return error.UnexpectedEndOfInput;

        if (!std.mem.eql(u8, self.input[self.pos..][0..expected.len], expected)) {
            return error.UnexpectedToken;
        }

        self.pos += expected.len;
    }

    fn parseNumber(self: *Parser) Error!f64 {
        const start = self.pos;

        if (self.pos < self.input.len and self.input[self.pos] == '-') {
            self.pos += 1;
        }

        if (self.pos >= self.input.len) return error.InvalidJson;

        if (self.input[self.pos] == '0') {
            self.pos += 1;

            if (self.pos < self.input.len and isDigit(self.input[self.pos])) {
                return error.InvalidJson;
            }
        } else if (self.input[self.pos] >= '1' and self.input[self.pos] <= '9') {
            self.pos += 1;

            while (self.pos < self.input.len and isDigit(self.input[self.pos])) : (self.pos += 1) {}
        } else {
            return error.InvalidJson;
        }

        if (self.pos < self.input.len and self.input[self.pos] == '.') {
            self.pos += 1;

            if (self.pos >= self.input.len or !isDigit(self.input[self.pos])) {
                return error.InvalidJson;
            }

            while (self.pos < self.input.len and isDigit(self.input[self.pos])) : (self.pos += 1) {}
        }

        if (self.pos < self.input.len and (self.input[self.pos] == 'e' or self.input[self.pos] == 'E')) {
            self.pos += 1;

            if (self.pos < self.input.len and (self.input[self.pos] == '+' or self.input[self.pos] == '-')) {
                self.pos += 1;
            }

            if (self.pos >= self.input.len or !isDigit(self.input[self.pos])) {
                return error.InvalidJson;
            }

            while (self.pos < self.input.len and isDigit(self.input[self.pos])) : (self.pos += 1) {}
        }

        const value = std.fmt.parseFloat(f64, self.input[start..self.pos]) catch return error.InvalidJson;

        if (std.math.isNan(value) or std.math.isInf(value)) return error.InvalidJson;

        return value;
    }
    fn parseString(self: *Parser) Error![]const u8 {
        self.pos += 1; // skip opening quote
        const start = self.pos;

        while (self.pos < self.input.len) {
            const byte = self.input[self.pos];

            if (byte == '"') {
                const raw = self.input[start..self.pos];

                self.pos += 1;

                if (!std.unicode.utf8ValidateSlice(raw)) return error.InvalidJson;

                return raw;
            }

            if (byte == '\\') {
                return self.parseEscapedString(start);
            }

            if (byte < 0x20) return error.InvalidJson;

            self.pos += 1;
        }

        return error.UnexpectedEndOfInput;
    }
    fn parseEscapedString(self: *Parser, start: usize) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;

        errdefer out.deinit(self.allocator);

        var chunk_start = start;

        while (self.pos < self.input.len) {
            const byte = self.input[self.pos];

            if (byte == '"') {
                const tail = self.input[chunk_start..self.pos];

                if (!std.unicode.utf8ValidateSlice(tail)) return error.InvalidJson;

                try out.appendSlice(self.allocator, tail);

                self.pos += 1;

                return try out.toOwnedSlice(self.allocator);
            }

            if (byte == '\\') {
                const prefix = self.input[chunk_start..self.pos];

                if (!std.unicode.utf8ValidateSlice(prefix)) return error.InvalidJson;

                try out.appendSlice(self.allocator, prefix);

                self.pos += 1;

                if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;

                const esc = self.input[self.pos];

                self.pos += 1;

                switch (esc) {
                    '"', '\\', '/' => try out.append(self.allocator, esc),
                    'b' => try out.append(self.allocator, '\x08'),
                    'f' => try out.append(self.allocator, '\x0c'),
                    'n' => try out.append(self.allocator, '\n'),
                    'r' => try out.append(self.allocator, '\r'),
                    't' => try out.append(self.allocator, '\t'),
                    'u' => {
                        const codepoint = try self.parseUnicodeEscape();
                        var utf8_buf: [4]u8 = undefined;

                        const encoded_len = std.unicode.utf8Encode(codepoint, &utf8_buf) catch {
                            return error.InvalidUnicodeEscape;
                        };

                        try out.appendSlice(self.allocator, utf8_buf[0..encoded_len]);
                    },
                    else => return error.InvalidJson,
                }

                chunk_start = self.pos;

                continue;
            }

            if (byte < 0x20) return error.InvalidJson;

            self.pos += 1;
        }

        return error.UnexpectedEndOfInput;
    }
    fn parseUnicodeEscape(self: *Parser) Error!u21 {
        const first = try self.parseHex4();

        if (first >= 0xDC00 and first <= 0xDFFF) {
            return error.InvalidUnicodeEscape;
        }

        if (first >= 0xD800 and first <= 0xDBFF) {
            if (self.pos + 6 > self.input.len) return error.InvalidUnicodeEscape;

            if (self.input[self.pos] != '\\' or self.input[self.pos + 1] != 'u') {
                return error.InvalidUnicodeEscape;
            }

            self.pos += 2;

            const second = try self.parseHex4();

            if (second < 0xDC00 or second > 0xDFFF) {
                return error.InvalidUnicodeEscape;
            }

            const high: u21 = first - 0xD800;
            const low: u21 = second - 0xDC00;

            return 0x10000 + ((high << 10) | low);
        }

        return first;
    }
    fn parseHex4(self: *Parser) Error!u16 {
        if (self.pos + 4 > self.input.len) return error.InvalidUnicodeEscape;

        var value: u16 = 0;

        for (self.input[self.pos..][0..4]) |ch| {
            const digit: u16 = switch (ch) {
                '0'...'9' => ch - '0',
                'a'...'f' => ch - 'a' + 10,
                'A'...'F' => ch - 'A' + 10,
                else => return error.InvalidUnicodeEscape,
            };

            value = (value << 4) | digit;
        }

        self.pos += 4;

        return value;
    }
    fn parseArray(
        self: *Parser,
        comptime ValueType: type,
        comptime MemberType: type,
        depth: usize,
    ) Error!ValueType {
        if (depth >= max_depth) return error.DepthLimitExceeded;

        self.pos += 1; // skip '['

        self.skipWhitespace();

        if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;

        if (self.input[self.pos] == ']') {
            self.pos += 1;

            return .{ .Array = &.{} };
        }

        var items: std.ArrayList(ValueType) = .empty;

        errdefer {
            for (items.items) |elem| deinitValueInto(ValueType, self.allocator, elem, self.input);

            items.deinit(self.allocator);
        }

        while (true) {
            {
                const elem = try self.parseValue(ValueType, MemberType, depth + 1);

                errdefer deinitValueInto(ValueType, self.allocator, elem, self.input);

                try items.append(self.allocator, elem);
            }

            self.skipWhitespace();

            if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;

            switch (self.input[self.pos]) {
                ',' => {
                    self.pos += 1;

                    self.skipWhitespace();

                    if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;
                    if (self.input[self.pos] == ']') return error.UnexpectedToken;
                },
                ']' => {
                    self.pos += 1;

                    return .{ .Array = try items.toOwnedSlice(self.allocator) };
                },
                else => return error.UnexpectedToken,
            }
        }
    }
    fn parseObject(
        self: *Parser,
        comptime ValueType: type,
        comptime MemberType: type,
        depth: usize,
    ) Error!ValueType {
        if (depth >= max_depth) return error.DepthLimitExceeded;

        self.pos += 1; // skip '{'

        self.skipWhitespace();

        if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;

        if (self.input[self.pos] == '}') {
            self.pos += 1;

            return .{ .Object = &.{} };
        }

        var members: std.ArrayList(MemberType) = .empty;

        errdefer {
            for (members.items) |member| {
                freeIfOwned(self.allocator, member.key, self.input);
                deinitValueInto(ValueType, self.allocator, member.value, self.input);
            }

            members.deinit(self.allocator);
        }

        while (true) {
            self.skipWhitespace();

            if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;
            if (self.input[self.pos] != '"') return error.UnexpectedToken;

            {
                const key = try self.parseString();

                errdefer freeIfOwned(self.allocator, key, self.input);
                self.skipWhitespace();

                if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;
                if (self.input[self.pos] != ':') return error.UnexpectedToken;

                self.pos += 1;

                const value = try self.parseValue(ValueType, MemberType, depth + 1);

                errdefer deinitValueInto(ValueType, self.allocator, value, self.input);

                try members.append(self.allocator, .{ .key = key, .value = value });
            }

            self.skipWhitespace();

            if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;

            switch (self.input[self.pos]) {
                ',' => {
                    self.pos += 1;

                    self.skipWhitespace();

                    if (self.pos >= self.input.len) return error.UnexpectedEndOfInput;
                    if (self.input[self.pos] == '}') return error.UnexpectedToken;
                },
                '}' => {
                    self.pos += 1;

                    return .{ .Object = try members.toOwnedSlice(self.allocator) };
                },
                else => return error.UnexpectedToken,
            }
        }
    }
};

fn isDigit(ch: u8) bool {
    return ch >= '0' and ch <= '9';
}
