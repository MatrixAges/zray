const std = @import("std");
const compiler = @import("compiler");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    if (args.len < 2) return error.MissingOutputPath;

    var lib = try compiler.library.buildStandardBundle(allocator);

    defer lib.deinit();

    const file = try std.Io.Dir.cwd().createFile(init.io, args[1], .{});

    defer file.close(init.io);

    try compiler.library.codec.writeBinaryFile(init.io, file, allocator, &lib);
}
