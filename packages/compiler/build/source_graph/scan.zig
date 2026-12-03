const std = @import("std");
pub const Kind = enum { source, module, call, template };
pub const Reference = struct { path: []const u8, kind: Kind };

pub fn read(b: *std.Build, absolute: []const u8, path: std.Build.LazyPath) ![]const u8 {
    b.dependOnFileContents(path);

    return std.Io.Dir.cwd().readFileAlloc(b.graph.io, absolute, b.allocator, .unlimited);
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

            if (std.mem.eql(u8, word, "from")) return .{ .path = path, .kind = .source };
            if (delimiter == '=' and std.mem.eql(u8, word, "module")) return .{ .path = path, .kind = .module };
            if (delimiter == '=' and std.mem.eql(u8, word, "fn")) return .{ .path = path, .kind = .call };
            if (delimiter == '(' and std.mem.eql(u8, word, "templateFile")) return .{ .path = path, .kind = .template };
        }

        return null;
    }
};

fn closingQuote(text: []const u8) ?usize {
    var pos: usize = 0;

    while (pos < text.len) : (pos += 1) {
        if (text[pos] == '"') return pos;
        if (text[pos] == '\\') pos += 1;
    }

    return null;
}
