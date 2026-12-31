const std = @import("std");
const rules = @import("cli_source");
pub const native_lookup = @import("zx").native_lookup;

pub const resolveNative = native_lookup.Resolver(&.{
    @import("package/manifest.zig"),
    @import("cli/build/native.zig"),
}).resolve;

pub const watch = @import("cli/watch.zig");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    var stdout_buffer: [4096]u8 = undefined;
    var stderr_buffer: [4096]u8 = undefined;
    var stdout_file = std.Io.File.Writer.initStreaming(.stdout(), init.io, &stdout_buffer);
    var stderr_file = std.Io.File.Writer.initStreaming(.stderr(), init.io, &stderr_buffer);
    const stdout = &stdout_file.interface;
    const stderr = &stderr_file.interface;

    defer stdout.flush() catch {};
    defer stderr.flush() catch {};

    const request = try rules.cli_exports.command_request(allocator, args[1..]);
    const check = @import("cli/rx/load.zig");

    const success = switch (request.action) {
        .Compilation => compile(init, args[1..], stdout, stderr) catch |err| switch (@as(anyerror, err)) {
            error.InternalOverflow => try reportInternalOverflow(stderr, "compilation"),
            else => return err,
        },
        .Help => help: {
            try stdout.writeAll(request.diagnostic.?);

            break :help true;
        },
        .UsageError => try invalid(stderr, request.diagnostic.?),
        .RxEntry => check.entry(init.io, allocator, init.gpa, request.path.?, request.project, request.std_bundle orelse true, init.environ_map, stderr) catch |err| switch (@as(anyerror, err)) {
            error.InternalOverflow => try reportInternalOverflow(stderr, "check-rx --entry"),
            else => return err,
        },
        .RxSources => check.sources(init.io, allocator, args[2..], stderr) catch |err| switch (@as(anyerror, err)) {
            error.InternalOverflow => try reportInternalOverflow(stderr, "check-rx"),
            else => return err,
        },
        .ReportUnreferenced => report: {
            const opts = request.report_unreferenced.?;

            break :report @import("compiler").unreferenced.runReports(init.io, allocator, .{
                .reports = opts.reports,
                .json_mode = opts.json_mode,
                .out_json = opts.out_json,
                .fail_on_findings = opts.fail_on_findings,
            }, stdout, stderr) catch |err| {
                try stderr.print("[report_unreferenced] ERROR: {s}\n", .{@errorName(err)});
                try stderr.flush();

                std.process.exit(2);
            };
        },
        .Map => map: {
            const result = try rules.inspect_map.executeIn(allocator, request.map.?, init.io);

            try stdout.writeAll(result.stdout);
            try stderr.writeAll(result.stderr);

            break :map result.ok;
        },
        .Show => show: {
            const result = try rules.inspect_show.executeIn(allocator, request.show.?, init.io);

            try stdout.writeAll(result.stdout);
            try stderr.writeAll(result.stderr);

            break :show result.ok;
        },
        .Profile => try @import("cli/profile_cmd.zig").runStatic(init.io, allocator, init.gpa, request.profile.?, init.environ_map, stdout, stderr),
        .Test => try @import("cli/test_cmd.zig").run(init, args[0], request.test_opts.?, stdout, stderr),
        else => packageCommand(init, request, args[2..], stdout, stderr) catch |err| switch (@as(anyerror, err)) {
            error.InternalOverflow => try reportInternalOverflow(stderr, "package command"),
            else => return err,
        },
    };

    try stdout.flush();

    if (!success) {
        try stderr.flush();

        std.process.exit(1);
    }
}

fn packageCommand(init: std.process.Init, request: anytype, args: []const []const u8, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !bool {
    const entry = rules.package_command;
    const constants = rules.cli_constants.@"zx.constants";
    const environment = init.environ_map;
    var arena = std.heap.ArenaAllocator.init(init.gpa);

    defer arena.deinit();

    const allocator = arena.allocator();
    var nonce: [16]u8 = undefined;
    const installing = request.action == .PackageInstall;

    if (installing) init.io.random(&nonce);

    const command = try rules.cli_exports.initial_package_command(allocator, &.{
        .request = request,
        .source = @import("bundle").index,
        .args = if (installing) args[1..] else args,
        .nonce = if (installing) &nonce else &.{},
        .limit = std.math.maxInt(usize),
        .cache_environment = .{
            .configured = environment.get(constants.toolchain_cache_override),
            .xdg = environment.get(constants.toolchain_xdg_cache),
            .home = environment.get(constants.toolchain_user_home),
            .local_app_data = environment.get(constants.toolchain_windows_cache),
        },
    });

    var stores: rules.@"package_command.State" = .{ .arena = &arena };

    defer stores.deinit();

    try stores.initialize();

    const Lease = std.meta.Child(@FieldType(rules.materialize_package_archive.zx_pending, "store_0"));

    defer inline for (@typeInfo(entry.zx_pending).@"struct".field_names) |field| {
        const state = @field(stores, field).*;

        if (comptime @TypeOf(state) == Lease) {
            if (state.path.len != 0) @import("toolchain_cache").clearToolchainStaging(init.io, state.path) catch {};
        }
    };

    const report = entry.executeIn(allocator, command, &stores, init.io) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow) return err;

        const Failure = std.meta.Child(@typeInfo(@TypeOf(rules.cli_exports.package_command_failure)).@"fn".param_types[1].?);
        var phase: @FieldType(Failure, "workspace_phase") = .Idle;

        inline for (@typeInfo(entry.zx_pending).@"struct".field_names) |field| {
            const store = @field(stores, field).*;

            if (comptime @hasField(@import("zx").facade.DerefOne(@TypeOf(store)), "workspace_operation")) phase = store.workspace_operation;
        }

        const message = try rules.cli_exports.package_command_failure(allocator, &.{ .command = command, .error_name = @errorName(err), .workspace_phase = phase });

        try stderr.writeAll(message orelse return err);

        return false;
    };

    if (report.out_of_memory orelse false) return error.OutOfMemory;
    if (report.diagnostic) |message| try stderr.writeAll(message);
    if (report.body) |body| try stdout.writeAll(body);

    if (report.graph) |graph| {
        var rows = std.heap.ArenaAllocator.init(init.gpa);

        defer rows.deinit();

        for (0..@as(usize, @intCast(graph.row_count))) |index| {
            try stdout.writeAll(try rules.cli_exports.graph_presentation_row(rows.allocator(), &.{ .members = graph.members.?, .graph = graph.loaded, .index = index, .count = graph.row_count }));

            _ = rows.reset(.retain_capacity);
        }
    }

    return report.success;
}

fn compile(init: std.process.Init, args: []const []const u8, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !bool {
    const parsed = try rules.cli_exports.arguments(init.arena.allocator(), .{
        .args = args,
        .maximum = std.math.maxInt(usize),
    });

    const options = parsed.options orelse {
        try stderr.writeAll(parsed.diagnostic.?);

        return false;
    };

    const backing = std.heap.smp_allocator;

    if (options.run) {
        try @import("cli/watch/interrupt.zig").run(init.io, backing, options, init.environ_map, stdout, stderr);
    } else if (options.watch) {
        try @import("cli/watch.zig").run(init.io, backing, options, init.environ_map, stdout, stderr);
    } else if (options.checking) {
        return @import("cli/loop_copy.zig").runCheck(init.io, backing, options, init.environ_map, stderr);
    } else if ((options.formatting or options.linting) and !options.semantic_lint and !options.workspace_lint) {
        const ok = try @import("cli/lint/batch.zig").run(init.io, backing, options, init.environ_map, stdout, stderr);

        if (ok and (options.warn_loop_copy or options.warn_redundant_widen or options.check_ownership)) {
            try @import("cli/loop_copy.zig").reportForInputs(init.io, backing, options, init.environ_map, stderr);
        }

        return ok;
    } else {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const result = try @import("cli/compilation/state.zig").run(.{
            .io = init.io,
            .allocator = arena.allocator(),
            .backing = backing,
            .concurrent_analysis = true,
            .options = options,
            .environment = init.environ_map,
            .stdout = stdout,
            .stderr = stderr,
        });

        if (result == .success and (options.warn_loop_copy or options.warn_shortcuts or options.warn_redundant_widen or options.check_ownership or options.semantic_lint) and (options.linting or (!options.formatting and !options.verifying and !options.fpga))) {
            if (!try @import("cli/loop_copy.zig").reportForSource(init.io, backing, options.input, options.project, options.std_bundle, init.environ_map, options.warn_loop_copy, options.warn_shortcuts or options.semantic_lint, options.semantic_lint, options.warn_redundant_widen, options.semantic_lint, options.check_ownership, stderr)) return false;
        }

        return result == .success;
    }

    return true;
}

fn reportInternalOverflow(writer: *std.Io.Writer, phase: []const u8) !bool {
    try writer.print("error: internal integer overflow (compiler bug) during {s}\n", .{phase});

    return false;
}

fn invalid(writer: *std.Io.Writer, message: []const u8) !bool {
    try writer.writeAll(message);

    return false;
}
