const std = @import("std");
const fixture = @import("fixture.zig");
const Dir = std.Io.Dir;

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const io = init.io;

    if (std.mem.eql(u8, args[1], "record-build")) {
        try run(io, allocator, args[4..]);
        try Dir.cwd().writeFile(io, .{ .sub_path = args[2], .data = args[3] });

        return;
    }

    try fixture.compare(allocator);

    const output = args[4];

    try checkObjects(io, allocator, args, try join(allocator, output, "four"), 4, true);
    try checkObjects(io, allocator, args, try join(allocator, output, "sixty-four"), fixture.count, false);

    std.debug.print("63/64 ABI views unchanged. Cache rebuilt 1/4 and 1/64 objects after the type edit.\n", .{});
}

fn checkObjects(io: std.Io, allocator: std.mem.Allocator, args: []const []const u8, output: []const u8, partitions: usize, legacy: bool) !void {
    const files = args[3];
    const generated = try join(allocator, output, "generated");
    const objects = try join(allocator, output, "objects");
    const log = try join(allocator, output, "calls");

    try Dir.cwd().deleteTree(io, objects);
    try Dir.cwd().deleteTree(io, log);
    try Dir.cwd().createDirPath(io, log);

    const standard = try join(allocator, files, "fixtures/standard.zig");
    const standard_arg = try std.fmt.allocPrint(allocator, "-Mzxc_standard={s}", .{standard});
    const record = try join(allocator, log, "%index%");

    const command: []const []const u8 = &.{
        args[1],
        args[0],
        generated,
        objects,
        try std.fmt.allocPrint(allocator, "{d}", .{partitions}),
        standard,
        "--",
        "record-build",
        record,
        "%index%",
        args[2],
        "build-obj",
        "--cache-dir",
        try join(allocator, output, "zig-cache"),
        "-fllvm",
        "-OReleaseSafe",
        "--dep",
        "zxc_abi",
        "--dep",
        "zxc_signatures",
        "--dep",
        "zxc_standard",
        "-Mroot=%generated%/part_%index%/root.zig",
        "-Mzxc_abi=%generated%/part_%index%_abi.zig",
        "--dep",
        "zxc_abi",
        "-Mzxc_signatures=%generated%/part_%index%/signatures.zig",
        "--dep",
        "zxc_abi",
        standard_arg,
        "--name",
        "zxc_partition_%index%",
        "-femit-bin=%objects%/zxc_partition_%index%.o",
    };

    const all = try allocator.alloc(usize, partitions);

    for (all, 0..) |*slot, index| slot.* = index;

    if (legacy) {
        try fixture.write(io, allocator, generated, try fixture.create(allocator, .legacy, partitions));
        try run(io, allocator, command);
        try calls(io, allocator, log, partitions, all);
        try executable(io, allocator, args[2], files, output, "64");
    }

    try fixture.write(io, allocator, generated, try fixture.create(allocator, .initial, partitions));
    try run(io, allocator, command);
    try calls(io, allocator, log, partitions, all);
    try executable(io, allocator, args[2], files, output, "64");
    try run(io, allocator, command);
    try calls(io, allocator, log, partitions, &.{});
    try fixture.write(io, allocator, generated, try fixture.create(allocator, .unrelated, partitions));
    try run(io, allocator, command);
    try calls(io, allocator, log, partitions, &.{1});
    try executable(io, allocator, args[2], files, output, "32");
}

fn executable(io: std.Io, allocator: std.mem.Allocator, zig: []const u8, files: []const u8, output: []const u8, expected: []const u8) !void {
    const source = try join(allocator, files, "fixtures/read.zig");
    const binary = try join(allocator, output, "verify");

    const arguments: []const []const u8 = &.{
        zig,
        "build-exe",
        "--cache-dir",
        try join(allocator, output, "zig-cache"),
        "-OReleaseSafe",
        try join(allocator, output, "objects/zxc_partition_0.o"),
        try join(allocator, output, "objects/zxc_partition_1.o"),
        try join(allocator, output, "objects/zxc_partition_2.o"),
        "--dep",
        "zxc_abi",
        try std.fmt.allocPrint(allocator, "-Mroot={s}", .{source}),
        try std.fmt.allocPrint(allocator, "-Mzxc_abi={s}/generated/types.zig", .{output}),
        try std.fmt.allocPrint(allocator, "-femit-bin={s}", .{binary}),
    };

    try run(io, allocator, arguments);
    try run(io, allocator, &.{ binary, expected });
}

fn calls(io: std.Io, allocator: std.mem.Allocator, log: []const u8, partitions: usize, expected: []const usize) !void {
    var directory = try Dir.cwd().openDir(io, log, .{ .iterate = true });

    defer directory.close(io);

    const seen = try allocator.alloc(bool, partitions);

    @memset(seen, false);

    var entries = directory.iterate();

    while (try entries.next(io)) |entry| {
        const number = try std.fmt.parseInt(usize, entry.name, 10);

        try std.testing.expect(number < seen.len);

        const contents = try directory.readFileAlloc(io, entry.name, allocator, .limited(32));

        try std.testing.expectEqualStrings(entry.name, contents);

        seen[number] = true;

        try directory.deleteFile(io, entry.name);
    }

    for (seen, 0..) |compiled, index| {
        try std.testing.expectEqual(std.mem.indexOfScalar(usize, expected, index) != null, compiled);
    }
}

fn run(io: std.Io, allocator: std.mem.Allocator, arguments: []const []const u8) !void {
    const result = try std.process.run(allocator, io, .{
        .argv = arguments,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    if (result.term != .exited or result.term.exited != 0) {
        std.debug.print("{s}\n{s}", .{ result.stdout, result.stderr });

        return error.ChildProcessFailed;
    }
}

fn join(allocator: std.mem.Allocator, parent: []const u8, child: []const u8) ![]const u8 {
    return std.fs.path.join(allocator, &.{ parent, child });
}
