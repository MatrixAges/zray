const std = @import("std");
const Scanner = @import("../partition.zig").Scanning;
const References = Scanner.References;
const parallel = @import("../output/parallel.zig");
const File = @import("../partition.zig").File;
const import_prefix = "@import(\"zxc_module_";

pub fn scanAll(arenas: parallel.Arenas, functions: []const File, scanner: *const Scanner, output: Scanner.Columns) !void {
    const batches = std.math.divCeil(usize, functions.len, Scanner.batch_size) catch unreachable;

    const Work = struct {
        functions: []const File,
        scanner: *const Scanner,
        output: Scanner.Columns,
        pub fn step(self: *const @This(), allocator: std.mem.Allocator, index: usize) !void {
            const first = index * Scanner.batch_size;
            const end = @min(first + Scanner.batch_size, self.functions.len);

            try self.scanner.scanSeed(allocator, self.functions[first..end], self.output.range(first, end));
        }
    };

    try parallel.eachSeed(arenas, batches, &Work{ .functions = functions, .scanner = scanner, .output = output });
}

pub fn references(allocator: std.mem.Allocator, source: []const u8, indices: *const @import("zx").bytes.Map(u32)) !References {
    var callees: std.ArrayList(u32) = .empty;
    var variants: std.ArrayList([]const u8) = .empty;
    var cursor: usize = 0;

    while (@import("../search.zig").find(source, cursor, import_prefix)) |at| {
        const name_start = at + "@import(\"".len;
        const quote = std.mem.indexOfScalarPos(u8, source, name_start, '"') orelse return error.UnterminatedImport;
        var member = quote + 1;

        while (member < source.len and source[member] == ')') member += 1;
        if (member >= source.len or source[member] != '.') return error.UnsupportedFunctionReference;

        const variant_start = member + 1;
        var variant_end = variant_start;

        while (variant_end < source.len and (std.ascii.isAlphanumeric(source[variant_end]) or source[variant_end] == '_')) variant_end += 1;

        cursor = variant_end;

        const callee = indices.get(source[name_start..quote]) orelse return error.MissingFunctionFile;

        try callees.append(allocator, callee);
        try variants.append(allocator, source[variant_start..variant_end]);
    }

    return .{ .callees = callees.items, .variants = variants.items };
}

pub fn inlineNames(allocator: std.mem.Allocator, source: []const u8) ![]const []const u8 {
    const marker = "pub inline fn ";
    const public_marker = "pub fn ";
    var names: std.ArrayList([]const u8) = .empty;
    var cursor: usize = 0;

    while (@import("../search.zig").find(source, cursor, marker)) |at| {
        cursor = at + marker.len;

        if (at != 0 and source[at - 1] != '\n') continue;

        const end = std.mem.indexOfScalarPos(u8, source, cursor, '(') orelse break;

        try names.append(allocator, source[cursor..end]);
    }

    cursor = 0;

    while (@import("../search.zig").find(source, cursor, public_marker)) |at| {
        cursor = at + public_marker.len;

        if (at != 0 and source[at - 1] != '\n') continue;

        const end = std.mem.indexOfScalarPos(u8, source, cursor, '(') orelse break;
        const line_end = std.mem.indexOfScalarPos(u8, source, end, '\n') orelse source.len;

        if (std.mem.indexOf(u8, source[end..line_end], ": anytype") != null) {
            try names.append(allocator, source[cursor..end]);
        }
    }

    return names.items;
}
