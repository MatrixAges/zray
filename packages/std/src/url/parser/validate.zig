const std = @import("std");
const fast = @import("bytes_backend");
const ipv4 = @import("../host/ipv4.zig");
const ipv6 = @import("../host/ipv6.zig");
const idna = @import("../host/idna/root.zig");
const percent = @import("../percent.zig");
const path_mod = @import("path.zig");
const stack_scratch_bytes = 512;

/// Zero-allocation sink for `url.canParse`. Records only the minimal scheme and
/// opaque-path metadata needed to validate relative URLs against a base.
pub const NoopSink = struct {
    scheme: []const u8 = "",
    has_opaque_path: bool = false,
    pub fn setScheme(self: *NoopSink, value: []const u8) void {
        self.scheme = value;
    }

    pub fn setOpaquePath(self: *NoopSink) void {
        self.has_opaque_path = true;
    }
};

pub fn canParse(allocator: std.mem.Allocator, input: []const u8, base: ?[]const u8) !bool {
    var base_clean_buf: [stack_scratch_bytes]u8 = undefined;
    var base_owned: ?[]u8 = null;

    defer if (base_owned) |buf| allocator.free(buf);

    var parent: ?NoopSink = null;

    if (base) |base_text| {
        const cleaned_base = try cleanNoop(allocator, base_text, &base_clean_buf, &base_owned);
        var sink: NoopSink = .{};

        validateUrl(allocator, &sink, cleaned_base, null) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return false,
        };

        parent = sink;
    }

    var input_clean_buf: [stack_scratch_bytes]u8 = undefined;
    var input_owned: ?[]u8 = null;

    defer if (input_owned) |buf| allocator.free(buf);

    const cleaned_input = try cleanNoop(allocator, input, &input_clean_buf, &input_owned);
    var sink: NoopSink = .{};

    validateUrl(allocator, &sink, cleaned_input, parent) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return false,
    };

    return true;
}

fn validateUrl(allocator: std.mem.Allocator, sink: *NoopSink, input: []const u8, base: ?NoopSink) !void {
    const hash = std.mem.indexOfScalar(u8, input, '#') orelse input.len;
    const question = std.mem.indexOfScalar(u8, input[0..hash], '?') orelse hash;
    const main = input[0..question];

    if (schemeEnd(main)) |colon| {
        const scheme = main[0..colon];

        sink.setScheme(scheme);

        const rest = main[colon + 1 ..];

        if (std.ascii.eqlIgnoreCase(scheme, "file")) {
            try validateFile(allocator, rest);
        } else if (isSpecialIgnoreCase(scheme)) {
            if (base != null and std.ascii.eqlIgnoreCase(base.?.scheme, scheme) and !std.mem.startsWith(u8, rest, "//")) {
                try validateRelative(allocator, scheme, rest);
            } else {
                try validateWithAuthority(allocator, scheme, std.mem.trimStart(u8, rest, "/\\"));
            }
        } else if (std.mem.startsWith(u8, rest, "//")) {
            try validateWithAuthority(allocator, scheme, rest[2..]);
        } else if (std.mem.startsWith(u8, rest, "/")) {
            // Hierarchical path append cannot fail validation.
        } else {
            sink.setOpaquePath();
        }
    } else {
        const parent = base orelse return error.InvalidUrl;

        sink.setScheme(parent.scheme);

        if (parent.has_opaque_path) {
            if (!std.mem.startsWith(u8, input, "#")) return error.InvalidUrl;

            sink.setOpaquePath();
        } else if (std.ascii.eqlIgnoreCase(parent.scheme, "file")) {
            try validateFile(allocator, main);
        } else {
            try validateRelative(allocator, parent.scheme, main);
        }
    }
}

fn validateRelative(allocator: std.mem.Allocator, scheme: []const u8, input: []const u8) !void {
    if (input.len == 0) return;

    const is_special = isSpecialIgnoreCase(scheme);

    if (slash(input[0], is_special) and input.len > 1 and slash(input[1], is_special)) {
        const rest = if (is_special) std.mem.trimStart(u8, input[2..], "/\\") else input[2..];

        return validateWithAuthority(allocator, scheme, rest);
    }
}

fn validateFile(allocator: std.mem.Allocator, input: []const u8) !void {
    if (input.len > 0 and slash(input[0], true)) {
        const rest = input[1..];

        if (rest.len > 0 and slash(rest[0], true)) {
            const authority = rest[1..];
            const boundary = std.mem.indexOfAny(u8, authority, "/\\") orelse authority.len;
            const name = authority[0..boundary];

            if (path_mod.drive(name)) return;
            if (name.len != 0) try validateHost(allocator, name, false);
        }
    }
}

fn validateWithAuthority(allocator: std.mem.Allocator, scheme: []const u8, input: []const u8) !void {
    const is_special = isSpecialIgnoreCase(scheme);
    const boundary = std.mem.indexOfAny(u8, input, if (is_special) "/\\" else "/") orelse input.len;

    try validateAuthority(allocator, is_special, input[0..boundary]);
}

fn validateAuthority(allocator: std.mem.Allocator, is_special: bool, input: []const u8) !void {
    var address = input;

    if (std.mem.lastIndexOfScalar(u8, input, '@')) |at| {
        address = input[at + 1 ..];

        if (address.len == 0) return error.InvalidUrl;
    }

    var bracketed = false;
    var boundary = address.len;

    for (address, 0..) |byte, index| {
        if (byte == '[') bracketed = true;
        if (byte == ']') bracketed = false;

        if (byte == ':' and !bracketed) {
            boundary = index;

            break;
        }
    }

    if (boundary == 0 and (is_special or boundary < address.len)) return error.InvalidUrl;
    try validateHost(allocator, address[0..boundary], !is_special);

    if (boundary < address.len) {
        const text = address[boundary + 1 ..];

        if (text.len == 0) return;

        var value: u32 = 0;

        for (text) |byte| {
            if (!std.ascii.isDigit(byte)) return error.InvalidUrl;

            value = value * 10 + byte - '0';

            if (value > 65535) return error.InvalidUrl;
        }
    }
}

fn validateHost(allocator: std.mem.Allocator, input: []const u8, is_opaque: bool) !void {
    if (std.mem.startsWith(u8, input, "[")) {
        if (!std.mem.endsWith(u8, input, "]")) return error.InvalidHost;

        _ = try ipv6.parse(input[1 .. input.len - 1]);

        return;
    }

    if (is_opaque) {
        if (!fast.isValidUtf8(input)) return error.InvalidHost;

        for (input) |byte| {
            if (forbidden(byte)) return error.InvalidHost;
        }

        return;
    }

    var decoded_buf: [stack_scratch_bytes]u8 = undefined;
    var decoded_owned: ?[]const u8 = null;

    defer if (decoded_owned) |buf| allocator.free(buf);

    const decoded: []const u8 = if (std.mem.indexOfScalar(u8, input, '%') == null)
        input

    else if (input.len <= decoded_buf.len)
        decodePercentInto(&decoded_buf, input)
    else blk: {
        const owned = try percent.decode(allocator, input);

        decoded_owned = owned;

        break :blk owned;
    };

    var is_ascii = true;

    for (decoded) |byte| {
        if (byte >= 128) {
            is_ascii = false;

            break;
        }
    }

    if (is_ascii) {
        if (decoded.len == 0) return error.InvalidHost;

        for (decoded) |byte| {
            if (forbidden(byte) or byte <= 0x1f or byte == '%' or byte == 0x7f) return error.InvalidHost;
        }

        if (ipv4.endsInNumber(decoded)) {
            _ = try ipv4.parse(decoded);
        }

        return;
    }

    // Non-ASCII domain: fall back to full IDNA validation via stack-first arena.
    var idna_buf: [2048]u8 = undefined;
    var fallback = std.heap.ArenaAllocator.init(allocator);

    defer fallback.deinit();

    var scratch = std.heap.BufferFirstAllocator.init(&idna_buf, fallback.allocator());
    const domain = try idna.toAscii(scratch.allocator(), decoded);

    if (domain.len == 0) return error.InvalidHost;

    for (domain) |byte| {
        if (forbidden(byte) or byte <= 0x1f or byte == '%' or byte == 0x7f) return error.InvalidHost;
    }

    if (ipv4.endsInNumber(domain)) {
        _ = try ipv4.parse(domain);
    }
}

fn decodePercentInto(out: []u8, input: []const u8) []const u8 {
    var out_len: usize = 0;
    var index: usize = 0;

    while (index < input.len) : (index += 1) {
        if (input[index] == '%' and input.len - index >= 3) {
            const high = std.fmt.charToDigit(input[index + 1], 16) catch null;
            const low = std.fmt.charToDigit(input[index + 2], 16) catch null;

            if (high != null and low != null) {
                out[out_len] = high.? * 16 + low.?;
                out_len += 1;
                index += 2;

                continue;
            }
        }

        out[out_len] = input[index];
        out_len += 1;
    }

    return out[0..out_len];
}

fn cleanNoop(
    allocator: std.mem.Allocator,
    input: []const u8,
    stack_buf: *[stack_scratch_bytes]u8,
    owned_out: *?[]u8,
) ![]const u8 {
    var start: usize = 0;
    var end = input.len;

    while (start < end and input[start] <= 0x20) : (start += 1) {}
    while (end > start and input[end - 1] <= 0x20) : (end -= 1) {}

    const trimmed = input[start..end];

    if (std.mem.indexOfAny(u8, trimmed, "\t\r\n") == null) return trimmed;

    if (trimmed.len <= stack_buf.len) {
        var len: usize = 0;

        for (trimmed) |byte| {
            if (byte != '\t' and byte != '\r' and byte != '\n') {
                stack_buf[len] = byte;
                len += 1;
            }
        }

        return stack_buf[0..len];
    }

    const buf = try allocator.alloc(u8, trimmed.len);
    var len: usize = 0;

    for (trimmed) |byte| {
        if (byte != '\t' and byte != '\r' and byte != '\n') {
            buf[len] = byte;
            len += 1;
        }
    }

    owned_out.* = buf;

    return buf[0..len];
}

fn schemeEnd(input: []const u8) ?usize {
    if (input.len == 0 or !std.ascii.isAlphabetic(input[0])) return null;

    for (input[1..], 1..) |byte, index| {
        if (byte == ':') return index;
        if (!std.ascii.isAlphanumeric(byte) and byte != '+' and byte != '-' and byte != '.') return null;
    }

    return null;
}

fn isSpecialIgnoreCase(scheme: []const u8) bool {
    return std.ascii.eqlIgnoreCase(scheme, "file") or
        std.ascii.eqlIgnoreCase(scheme, "ftp") or
        std.ascii.eqlIgnoreCase(scheme, "http") or
        std.ascii.eqlIgnoreCase(scheme, "https") or
        std.ascii.eqlIgnoreCase(scheme, "ws") or
        std.ascii.eqlIgnoreCase(scheme, "wss");
}

fn slash(byte: u8, is_special: bool) bool {
    return byte == '/' or (is_special and byte == '\\');
}

fn forbidden(byte: u8) bool {
    return std.mem.indexOfScalar(u8, "\x00\t\n\r #/:<>?@[\\]^|", byte) != null;
}
