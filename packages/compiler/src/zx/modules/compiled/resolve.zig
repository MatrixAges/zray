const std = @import("std");
const zx = @import("zx");
const compiled = @import("../compiled.zig");
const registry = @import("../project/target/registry.zig");

pub const Result = union(enum) { found: usize, missing, conflict };

pub fn cached(libraries: []const compiled.Library, target: compiled.Target) Result {
    const match = registry.select(libraries, "instance", target.instance, false);
    const path = if (match.first) |index| libraries[index].artifact else null;
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    return classify(empty.allocator(), match, path, null, target.artifact) catch unreachable;
}

pub fn library(allocator: std.mem.Allocator, libraries: []const compiled.Library, root: []const u8, target: compiled.Target) std.mem.Allocator.Error!Result {
    const match = registry.select(libraries, "instance", target.instance, true);
    const path = if (match.first) |index| libraries[index].artifact else null;
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    return classify(scratch.allocator(), match, path, root, target.artifact);
}

fn classify(allocator: std.mem.Allocator, match: registry.Match, registered: ?[]const u8, root: ?[]const u8, requested: []const u8) std.mem.Allocator.Error!Result {
    if (comptime @import("parser_options").generated_parser) {
        const rule = @import("generated_compiled_import_resolution");
        const input: std.meta.Child(rule.Input) = .{ .duplicate = match.duplicate, .registered = registered, .root = root, .requested = requested };

        const status = zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
            else => unreachable,
        };

        return switch (status) {
            .Found => .{ .found = match.first.? },
            .Missing => .missing,
            .Conflict => .conflict,
        };
    }

    const index = match.first orelse return .missing;

    if (match.duplicate) return .conflict;

    const registered_path = registered orelse return .conflict;
    const path = if (root) |base| try std.fs.path.resolve(allocator, &.{ base, registered_path }) else registered_path;

    return if (zx.bytes.equal(path, requested)) .{ .found = index } else .conflict;
}
