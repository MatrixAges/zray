const std = @import("std");
const source = @import("cli_source");
const testing = std.testing;

fn parse(allocator: std.mem.Allocator, extra: []const []const u8) @typeInfo(@TypeOf(source.cli_exports.arguments)).@"fn".return_type.? {
    const args = try std.mem.concat(allocator, []const u8, &.{ &.{ "build", "main.rx", "--out", "app" }, extra });

    return source.cli_exports.arguments(allocator, .{
        .args = args,
        .maximum = std.math.maxInt(usize),
    });
}

test "build rejects invalid, duplicate and library backend options" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const Case = struct { args: []const []const u8, message: []const u8 };

    for ([_]Case{
        .{ .args = &.{"--backend=auto"}, .message = "invalid value 'auto' for '--backend'" },
        .{ .args = &.{ "--backend", "llvm", "--backend=self-hosted" }, .message = "duplicate option '--backend'" },
        .{ .args = &.{ "--mode", "lib", "--backend", "llvm" }, .message = "'--mode lib' cannot be combined" },
    }) |case| {
        const parsed = try parse(arena.allocator(), case.args);

        try testing.expect(parsed.options == null);
        try testing.expect(std.mem.indexOf(u8, parsed.diagnostic.?, case.message) != null);
    }
}

test "build selects the Zig backend once per command" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    const debug = [_][]const u8{ "--optimize", "debug" };

    const Case = struct {
        arch: []const u8,
        args: []const []const u8,
        wasm: bool = false,
        host_linker: bool = true,
        self_hosted: bool,
    };

    for ([_]Case{
        .{ .arch = "x86_64", .args = &debug, .self_hosted = true },
        .{ .arch = "x86_64", .args = &(debug ++ [_][]const u8{"--backend=llvm"}), .self_hosted = false },
        .{ .arch = "x86_64", .args = &debug, .host_linker = false, .self_hosted = false },
        .{ .arch = "aarch64", .args = &debug, .self_hosted = false },
        .{ .arch = "aarch64", .args = &(debug ++ [_][]const u8{ "--target", "x86_64-linux" }), .self_hosted = false },
        .{ .arch = "x86_64", .args = &(debug ++ [_][]const u8{ "--target", "x86_64-linux" }), .self_hosted = false },
        .{ .arch = "x86_64", .args = &.{}, .self_hosted = false },
        .{ .arch = "aarch64", .args = &.{"--backend=self-hosted"}, .self_hosted = true },
        .{ .arch = "x86_64", .args = &(debug ++ [_][]const u8{ "--host", "node" }), .self_hosted = false },
        .{ .arch = "x86_64", .args = &.{ "--target", "wasm32-freestanding", "--backend=self-hosted" }, .wasm = true, .self_hosted = false },
    }) |case| {
        const parsed = try parse(allocator, case.args);
        const options = parsed.options orelse return error.InvalidBuildOptions;

        const prefix = try source.backend_command_prefix.executeIn(allocator, .{ .spec = .{
            .selection = .{
                .backend = options.backend,
                .target = options.target,
                .host_arch = case.arch,
                .host_linker = case.host_linker,
            },
            .optimize = @tagName(options.optimize),
            .tool = "zig",
            .library = "lib",
            .node = options.host == .node,
            .wasm = case.wasm,
            .node_library = null,
            .server = null,
            .files = null,
            .libraries = &.{},
            .library_paths = &.{},
            .libc = false,
        } });

        var count: usize = 0;

        for (prefix) |arg| {
            if (std.mem.eql(u8, arg, "-fno-llvm")) count += 1;
        }

        try testing.expectEqual(@as(usize, @intFromBool(case.self_hosted)), count);
    }
}
