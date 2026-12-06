const std = @import("std");
const Driver = @import("driver.zig");
const facade = @import("zx").facade;
const rules = @import("partition_rules");
const request_rule = facade.OperationWith(rules.host_facade, "PartitionRequestParse", "partition_request_parse", .{ .wrap_out = true });
const selection_rule = facade.Operation(rules.host_facade, "PartitionCacheSelection", "partition_cache_selection");

/// Compiles the partitions of a generated tree into one object each, in a directory kept across builds:
///
///     partition-objects <zig> <generated> <objects> <count> [<input directory>...] -- <build-obj arguments>
///
/// A partition is recompiled only when its digest changes: the content hashes the generator's file manifest lists for
/// its directory (including the ABI view digest and local signatures), the build-obj arguments, the Zig executable and every
/// input file or directory. One Zig process per changed partition replaces a cache check per partition. In the arguments,
/// `%generated%`, `%objects%` and `%index%` stand for the tree, the object directory and the partition number.
pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const request = try request_rule.executeCanonical(allocator, args) orelse return error.MissingArguments;
    const count = try std.fmt.parseInt(u32, request.count, 10);
    const cwd = std.Io.Dir.cwd();
    const manifest_path = try std.fs.path.join(allocator, &.{ request.generated, ".zxc-files" });
    const text = try cwd.readFileAlloc(init.io, manifest_path, allocator, .unlimited);

    const selected = try selection_rule.executeCanonical(allocator, .{
        .text = text,
        .count = count,
    });

    const executable = try cwd.statFile(init.io, request.zig, .{});
    const types = selected.types orelse return error.MissingGeneratedFile;
    const signatures = selected.signatures orelse return error.MissingGeneratedFile;

    const sharded = for (selected.paths) |path| {
        if (std.mem.eql(u8, path, "part_0/abi.hash")) break true;
    } else false;

    const input: facade.DerefOne(Driver.Input) = .{
        .arguments = try compileArguments(allocator, request.arguments, sharded),
        .external = request.inputs,
        .generated = request.generated,
        .hashes = selected.hashes,
        .members = selected.members,
        .objects = request.objects,
        .offsets = selected.offsets,
        .paths = selected.paths,
        .modified = @bitCast(@as(i64, @truncate(executable.mtime.nanoseconds))),
        .signatures = if (sharded) 0 else signatures,
        .size = executable.size,
        .types = if (sharded) 0 else types,
        .zig = request.zig,
    };

    if (try Driver.execute(allocator, init.io, if (comptime @typeInfo(Driver.Input) == .pointer) &input else input)) return error.PartitionCompileFailed;
}

fn compileArguments(allocator: std.mem.Allocator, arguments: []const []const u8, sharded: bool) ![]const []const u8 {
    if (sharded) return arguments;

    // Pinned stage0 generators can still publish the original single ABI and signature modules.
    const compatible = try allocator.dupe([]const u8, arguments);

    for (compatible) |*argument| {
        if (std.mem.eql(u8, argument.*, "-Mzxc_abi=%generated%/part_%index%_abi.zig")) {
            argument.* = "-Mzxc_abi=%generated%/types.zig";
        } else if (std.mem.eql(u8, argument.*, "-Mzxc_signatures=%generated%/part_%index%/signatures.zig")) {
            argument.* = "-Mzxc_signatures=%generated%/signatures.zig";
        }
    }

    return compatible;
}
