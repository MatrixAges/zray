const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const root = @import("../root.zig");
const compiled = frontend.project.compiled;
const Binary = compiled.host_input.Binary;
const arch = @import("encode.zig").architecture;
const materialize = @import("materialize.zig");
const inspect_mod = @import("inspect.zig");
pub const Toc = inspect_mod.Toc;
pub const Sliced = struct { library: root.Result, content_digest: [32]u8 };
pub const inspect = inspect_mod.inspect;

pub fn isBinary(bytes: []const u8) bool { return bytes.len >= 4 and std.mem.eql(u8, bytes[0..4], "ZXSB"); }

fn runDecode(allocator: std.mem.Allocator, bytes: []const u8, selected: ?[]const []const u8, verify: bool) root.codec.Error!Binary.decode.ValueOutput {
    const out = Binary.decode.executeCanonical(allocator, .{ .bytes = bytes, .expected_ir_version = zx.ir_version, .expected_architecture = arch, .selected_exports = selected, .verify_sha256 = verify, .scalar_count = std.enums.values(zx.ir.Scalar).len }) catch |err| return materialize.mapErr(err);

    try materialize.checkStatus(out.status);

    return out;
}

pub fn decodeFull(allocator: std.mem.Allocator, bytes: []const u8, names: ?*compiled.ExportIndex) root.codec.Error!root.Result {
    var arena = std.heap.ArenaAllocator.init(allocator);
    var res = blk: { errdefer arena.deinit(); break :blk try materialize.build(&arena, try runDecode(arena.allocator(), bytes, null, true), true); };

    errdefer res.deinit();

    if (names) |index| {
        index.* = try compiled.ExportIndex.init(res.arena.allocator(), res.exports.len);

        try compiled.validateIndexed(allocator, res.graph(), index);
    } else try compiled.validate(allocator, res.graph());

    return res;
}

pub fn decodeSlice(allocator: std.mem.Allocator, bytes: []const u8, selected_exports: []const []const u8) root.codec.Error!Sliced {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const out = try runDecode(arena.allocator(), bytes, selected_exports, false);

    return .{ .library = try materialize.build(&arena, out, false), .content_digest = out.content_digest[0..32].* };
}
