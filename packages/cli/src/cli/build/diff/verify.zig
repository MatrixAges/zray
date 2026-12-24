const std = @import("std");
const compiler = @import("compiler");
const Compile = @import("../../compilation/state.zig");
const Loaded = @import("../../project.zig").Loaded;
const Paths = @import("toolchain_cache").Paths;
const channel = @import("channel.zig");
const runtime = @import("runtime.zig");
pub const isEnabled = channel.isEnabled;

pub fn verify(context: *const Compile.Context, bundle: *const compiler.zig.ModuleBundle, project: *const Loaded, toolchain: Paths, primary: Compile.Status, run_single: anytype) !Compile.Status {
    const output = context.options.output orelse return primary;
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const shadow_options = (try channel.select(context.options, context.environment, context.stderr)) orelse return .failed;
    const alt_out = try std.fmt.allocPrint(arena.allocator(), "{s}.zxc-diff-alt", .{output});

    defer std.Io.Dir.cwd().deleteFile(context.io, alt_out) catch {};

    var shadow_ctx = context.*;
    shadow_ctx.watch = null;
    shadow_ctx.options = shadow_options;
    shadow_ctx.options.output = alt_out;

    const shadow = try run_single(&shadow_ctx, bundle, project, toolchain);

    if (primary != shadow) {
        try context.stderr.print("error[backend-diff]: status mismatch primary={t} shadow={t}\n", .{ primary, shadow });

        return .failed;
    }

    if (primary != .success or !runtime.shouldRun(context.options, context.environment)) return primary;

    return runtime.compare(context, output, alt_out);
}
