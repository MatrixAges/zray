const std = @import("std");
const Compile = @import("../compilation/state.zig");
const pkgs = @import("pkgs");
const Error = error{ OutOfMemory, Canceled };
const Layout = @import("cli_abi").native.@"zig:lint_workflow_host".Layout;

pub fn toLayout(kind: @FieldType(Compile.Options, "config_kind")) Layout {
    return switch (kind orelse return .Unknown) {
        .manifest => .Manifest,
        .index => .Index,
        .lock => .Lock,
    };
}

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

    const result = try @import("cli_source").configuration_workflow.executeIn(arena.allocator(), &.{
        .path = context.options.input,
        .input_path = context.options.input,
        .explicit_kind = toLayout(context.options.config_kind),
        .linting = context.options.linting,
        .check = context.options.check,
        .write = context.options.write,
    }, context.io);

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

fn errorName(err: anyerror) Error![]const u8 {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled => error.Canceled,
        else => @errorName(err),
    };
}

pub fn validateConfiguration(allocator: std.mem.Allocator, input: []const u8, lock: bool) Error!?[]const u8 {
    if (lock) {
        const checked = pkgs.Lock.parse(allocator, input) catch |err| return try errorName(err);

        checked.deinit();
    } else {
        const checked = pkgs.Index.parse(allocator, input) catch |err| return try errorName(err);

        checked.deinit();
    }

    return null;
}
