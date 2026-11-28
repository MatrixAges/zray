const std = @import("std");
const compiler = @import("compiler");
const State = @import("../build.zig").State;
const process = @import("backend_protocol").process;
const Error = @import("../sources/effects.zig").Error;
const NativeTranslation = @import("cli_abi").layouts.@"zig:native_build_host".NativeTranslation;

pub fn spawnNativeTranslation(
    allocator: std.mem.Allocator,
    handle: *const anyopaque,
    arguments: []const []const u8,
    observed: bool,
) (Error || std.mem.Allocator.Error)!?*const NativeTranslation {
    const self = State.get(handle);
    const translation = &self.translation.?;
    var result = process.run(self.context.io, translation.arena.child_allocator, arguments, &self.environment.?, .translation) catch |err| return self.failure.save(err);
    var transferred = false;

    defer if (!transferred) result.deinit();

    if (!result.succeeded) {
        translation.pending = result;
        transferred = true;

        return null;
    }

    const digest = try allocator.dupe(u8, &result.digest.?);

    if (observed) {
        try translation.responses.append(translation.arena.allocator(), result);

        transferred = true;
    }

    const generated = try allocator.create(NativeTranslation);

    generated.* = .{ .digest = digest, .adapter = try compiler.zig.host.cAdapter(allocator) };

    return generated;
}
