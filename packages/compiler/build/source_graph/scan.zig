const std = @import("std");
pub const Kind = enum { source, module, call, template };
pub const Reference = struct { path: []const u8, kind: Kind };
pub const LocalPrefix = struct { name: []const u8, target: []const u8 };

pub fn read(b: *std.Build, absolute: []const u8, path: std.Build.LazyPath) ![]const u8 {
    b.dependOnFileContents(path);

    return std.Io.Dir.cwd().readFileAlloc(b.graph.io, absolute, b.allocator, .unlimited);
}

pub fn scanLocalPrefixes(allocator: std.mem.Allocator, source: []const u8) ![]const LocalPrefix {
    var list: std.ArrayList(LocalPrefix) = .empty;
    var lines = std.mem.splitAny(u8, source, "\r\n");

    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t");

        if (parseZxLocalPrefix(line)) |prefix| {
            try list.append(allocator, prefix);
        }
    }

    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, source, pos, "<Prefix")) |start| {
        const after_tag = start + "<Prefix".len;

        if (after_tag >= source.len or !isWhitespace(source[after_tag])) {
            pos = after_tag;

            continue;
        }

        const tag_end = findTagEnd(source[after_tag..]) orelse break;
        const attrs = source[after_tag .. after_tag + tag_end];

        if (parseRxPrefixAttrs(attrs)) |prefix| {
            try list.append(allocator, prefix);
        }

        pos = after_tag + tag_end + 1;
    }

    return list.toOwnedSlice(allocator);
}

pub const Scanner = struct {
    remaining: []const u8,
    pub fn next(scanner: *Scanner) ?Reference {
        while (std.mem.findScalar(u8, scanner.remaining, '"')) |open| {
            const before = std.mem.trimEnd(u8, scanner.remaining[0..open], " \t\r\n");
            const quoted = scanner.remaining[open + 1 ..];
            const close = closingQuote(quoted) orelse return null;
            const path = quoted[0..close];
            scanner.remaining = quoted[close + 1 ..];

            if (std.mem.endsWith(u8, path, ".tpl")) return .{ .path = path, .kind = .template };
            if (before.len == 0) continue;

            const delimiter = before[before.len - 1];

            const prefix = if (delimiter == '=' or delimiter == '(')
                std.mem.trimEnd(u8, before[0 .. before.len - 1], " \t\r\n")
            else
                before;

            const start = if (std.mem.findLastAny(u8, prefix, " \t\r\n<.")) |pos| pos + 1 else 0;
            const word = prefix[start..];

            if (std.mem.eql(u8, word, "from")) {
                if (delimiter == '=' and isRxPrefixTag(before)) continue;
                if (delimiter != '=' and isZxPrefixFrom(before)) continue;

                return .{ .path = path, .kind = .source };
            }

            if (delimiter == '=' and std.mem.eql(u8, word, "module")) return .{ .path = path, .kind = .module };
            if (delimiter == '=' and std.mem.eql(u8, word, "fn")) return .{ .path = path, .kind = .call };
            if (delimiter == '(' and std.mem.eql(u8, word, "templateFile")) return .{ .path = path, .kind = .template };
        }

        return null;
    }
};

fn isWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

fn findTagEnd(text: []const u8) ?usize {
    var pos: usize = 0;

    while (pos < text.len) : (pos += 1) {
        if (text[pos] == '>') return pos;

        if (text[pos] == '"') {
            const close = closingQuote(text[pos + 1 ..]) orelse return null;

            pos += 1 + close;
        }
    }

    return null;
}

fn parseZxLocalPrefix(line: []const u8) ?LocalPrefix {
    var iter = std.mem.tokenizeAny(u8, line, " \t");
    const first = iter.next() orelse return null;

    if (!std.mem.eql(u8, first, "import")) return null;

    const second = iter.next() orelse return null;

    if (!std.mem.eql(u8, second, "prefix")) return null;

    const name = iter.next() orelse return null;
    const fourth = iter.next() orelse return null;

    if (!std.mem.eql(u8, fourth, "from")) return null;

    const rest = std.mem.trimStart(u8, iter.rest(), " \t");

    if (rest.len < 2 or rest[0] != '"') return null;

    const close = closingQuote(rest[1..]) orelse return null;

    return .{ .name = name, .target = rest[1 .. 1 + close] };
}

fn parseRxPrefixAttrs(attrs: []const u8) ?LocalPrefix {
    var as_val: ?[]const u8 = null;
    var from_val: ?[]const u8 = null;
    var pos: usize = 0;

    while (pos < attrs.len) {
        while (pos < attrs.len and (isWhitespace(attrs[pos]) or attrs[pos] == '/')) : (pos += 1) {}
        if (pos >= attrs.len) break;

        const name_start = pos;

        while (pos < attrs.len and !isWhitespace(attrs[pos]) and attrs[pos] != '=' and attrs[pos] != '/') : (pos += 1) {}

        const attr_name = attrs[name_start..pos];

        while (pos < attrs.len and isWhitespace(attrs[pos])) : (pos += 1) {}
        if (pos >= attrs.len or attrs[pos] != '=') continue;

        pos += 1;

        while (pos < attrs.len and isWhitespace(attrs[pos])) : (pos += 1) {}
        if (pos >= attrs.len) break;

        if (attrs[pos] == '"') {
            pos += 1;
            const close = closingQuote(attrs[pos..]) orelse return null;
            const attr_val = attrs[pos .. pos + close];

            pos += close + 1;

            if (std.mem.eql(u8, attr_name, "as")) {
                as_val = attr_val;
            } else if (std.mem.eql(u8, attr_name, "from")) {
                from_val = attr_val;
            }
        } else {
            while (pos < attrs.len and !isWhitespace(attrs[pos])) : (pos += 1) {}
        }
    }

    return .{ .name = as_val orelse return null, .target = from_val orelse return null };
}

fn isRxPrefixTag(before: []const u8) bool {
    const open = std.mem.findScalarLast(u8, before, '<') orelse return false;

    if (std.mem.findScalar(u8, before[open + 1 ..], '>') != null) return false;

    const tag = before[open + 1 ..];

    return tag.len > "Prefix".len and std.mem.startsWith(u8, tag, "Prefix") and isWhitespace(tag["Prefix".len]);
}

fn isZxPrefixFrom(before: []const u8) bool {
    const line_start = if (std.mem.findLastAny(u8, before, "\r\n;")) |pos| pos + 1 else 0;
    const stmt = before[line_start..];
    var iter = std.mem.tokenizeAny(u8, stmt, " \t");
    const t0 = iter.next() orelse return false;
    const t1 = iter.next() orelse return false;

    _ = iter.next() orelse return false;

    const t3 = iter.next() orelse return false;

    return iter.next() == null and std.mem.eql(u8, t0, "import") and std.mem.eql(u8, t1, "prefix") and std.mem.eql(u8, t3, "from");
}

fn closingQuote(text: []const u8) ?usize {
    var pos: usize = 0;

    while (pos < text.len) : (pos += 1) {
        if (text[pos] == '"') return pos;
        if (text[pos] == '\\') pos += 1;
    }

    return null;
}
