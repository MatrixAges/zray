const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const root = @import("../root.zig");
const Binary = frontend.project.compiled.host_input.Binary;
const arch = @import("encode.zig").architecture;
const materialize = @import("materialize.zig");

pub const Toc = struct { arena: std.heap.ArenaAllocator, content_digest: [32]u8, names: []const []const u8, has_function: []const bool, pub fn deinit(self: *Toc) void { self.arena.deinit(); } };

pub fn inspect(allocator: std.mem.Allocator, bytes: []const u8) root.codec.Error!Toc {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const out = Binary.inspect.executeCanonical(arena.allocator(), .{ .bytes = bytes, .expected_ir_version = zx.ir_version, .expected_architecture = arch }) catch |err| return materialize.mapErr(err);

    try materialize.checkStatus(out.status);

    return .{ .arena = arena, .content_digest = out.content_digest[0..32].*, .names = out.export_names, .has_function = out.export_has_function };
}
