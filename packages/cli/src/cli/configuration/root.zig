const std = @import("std");
const Compile = @import("../compilation/state.zig");
const pkgs = @import("pkgs");
const Error = error{ OutOfMemory, Canceled };
const layouts = @import("cli_abi").layouts.@"zig:lint_workflow_host";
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

const Token = layouts.JsonToken;
const Json = layouts.ConfigurationJson;

pub fn checkConfigurationJson(allocator: std.mem.Allocator, input: []const u8, lock: bool) Error!*const Json {
    const result = try allocator.create(Json);
    result.* = .{ .error_name = null, .tokens = &.{} };

    result.tokens = validateJson(allocator, input, lock) catch |err| {
        result.error_name = try errorName(err);

        return result;
    };

    return result;
}

fn validateJson(allocator: std.mem.Allocator, input: []const u8, lock: bool) ![]const *const Token {
    if (lock) {
        const checked = try pkgs.Lock.parse(allocator, input);

        checked.deinit();

        return &.{};
    }

    const checked = try pkgs.Index.parse(allocator, input);

    checked.deinit();

    var scanner = std.json.Scanner.initCompleteInput(allocator, input);

    defer scanner.deinit();

    var tokens: std.ArrayList(*const Token) = .empty;

    while (true) {
        const value = try scanner.nextAlloc(allocator, .alloc_if_needed);

        const token: Token = switch (value) {
            .object_begin => .{ .kind = .OpenObject, .text = "" },
            .object_end => .{ .kind = .CloseObject, .text = "" },
            .array_begin => .{ .kind = .OpenArray, .text = "" },
            .array_end => .{ .kind = .CloseArray, .text = "" },
            .true => .{ .kind = .Scalar, .text = "true" },
            .false => .{ .kind = .Scalar, .text = "false" },
            .null => .{ .kind = .Scalar, .text = "null" },
            inline .number, .allocated_number => |text| .{ .kind = .Scalar, .text = text },
            inline .string, .allocated_string => |text| .{ .kind = .Text, .text = text },
            .end_of_document => break,
            else => unreachable,
        };

        const item = try allocator.create(Token);

        item.* = token;

        try tokens.append(allocator, item);
    }

    return tokens.toOwnedSlice(allocator);
}
