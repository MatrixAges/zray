const std = @import("std");
const rx = @import("rx");

pub fn entry(io: std.Io, allocator: std.mem.Allocator, scratch: std.mem.Allocator, path: []const u8, project: ?[]const u8, writer: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    return @import("load.zig").check(io, arena.allocator(), allocator, scratch, path, project, writer);
}

pub fn sources(io: std.Io, allocator: std.mem.Allocator, paths: []const []const u8, writer: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const loaded = try @import("cli_source").read_rx_check_sources.executeIn(temporary, paths, io);

    if (loaded.diagnostic) |message| {
        try writer.writeAll(message);

        return false;
    }

    const documents = try temporary.alloc(rx.TextSource, loaded.entries.len);

    for (loaded.entries, documents) |loaded_source, *document| {
        document.* = .{ .path = loaded_source.path, .source = loaded_source.source };
    }

    return validate(allocator, documents, writer);
}

fn validate(allocator: std.mem.Allocator, documents: []const rx.TextSource, writer: *std.Io.Writer) !bool {
    var result = try rx.parseModules(allocator, documents);

    defer result.deinit();

    if (result.value == .diagnostic) {
        const diagnostic = result.value.diagnostic;

        return report(writer, documents[diagnostic.source_index].path, diagnostic.issue);
    }

    return true;
}

pub fn report(writer: *std.Io.Writer, path: []const u8, issue: rx.Diagnostic) !bool {
    try writer.print("{s}:{d}:{d}: {t}: {s}\n", .{ path, issue.location.line, issue.location.column, issue.code, issue.message });

    return false;
}
