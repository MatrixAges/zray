const std = @import("std");
const manifest = @import("../../package/manifest.zig");
const Scanner = @import("manifest_yaml_scanner");
const rule = @import("cli_source").manifest_format;
pub const Formatted = struct { bytes: []const u8, allocated: bool = true };

pub fn format(allocator: std.mem.Allocator, source: []const u8, path: []const u8, errors: *std.Io.Writer) !?Formatted {
    var original = try manifest.parse(allocator, source);

    defer original.deinit();

    if (original.value == .diagnostic) {
        const issue = original.value.diagnostic;

        try errors.print("{s}:{d}:{d}: manifest: {s}\n", .{ path, issue.line, issue.column, issue.message });

        return null;
    }

    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    _ = try std.unicode.Utf8View.init(source);

    const temporary = scratch.allocator();
    const tokens = try Scanner.read(temporary, source);

    const formatted_view = try rule.executeIn(temporary, &.{
        .tokens = &.{
            .kinds = tokens.kinds,
            .starts = tokens.starts,
            .ends = tokens.ends,
            .block_scalars = tokens.block_scalars,
        },
        .source = source,
    }) orelse return .{ .bytes = source, .allocated = false };

    const formatted = try allocator.dupe(u8, formatted_view);

    errdefer allocator.free(formatted);

    var updated = try manifest.parse(allocator, formatted);

    defer updated.deinit();

    if (updated.value != .data) return error.ConfigurationSemanticsChanged;

    const before = try std.json.Stringify.valueAlloc(allocator, original.value.data, .{});

    defer allocator.free(before);

    const after = try std.json.Stringify.valueAlloc(allocator, updated.value.data, .{});

    defer allocator.free(after);

    if (!std.mem.eql(u8, before, after)) return error.ConfigurationSemanticsChanged;

    return .{ .bytes = formatted };
}
