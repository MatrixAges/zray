const std = @import("std");
const Compile = @import("../compilation/state.zig");

pub fn run(context: Compile.Context) !Compile.Status {
    return execute(context) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        try context.stderr.print("{s}: configuration: {s}\n", .{ context.options.input, @errorName(err) });

        return .failed;
    };
}

fn execute(context: Compile.Context) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const result = try @import("cli_source").configuration_workflow.executeIn(arena.allocator(), &context.options, context.io);

    return report(context, result);
}

pub fn report(context: Compile.Context, result: anytype) !Compile.Status {
    if (result.error_name) |name| {
        try context.stderr.print("{s}: configuration: {s}\n", .{ context.options.input, name });

        return .failed;
    }

    if (result.diagnostic) |diagnostic| try context.stderr.writeAll(diagnostic);
    if (result.output) |output| try context.stdout.writeAll(output);

    return if (result.valid) .success else .failed;
}
