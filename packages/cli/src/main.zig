const std = @import("std");
const rules = @import("cli_source");
const package_usage = rules.package_command_usage.@"zx.constants";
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

    const request = try rules.command_request.executeIn(allocator, args[1..]);
    const check = @import("cli/rx/load.zig");

    const success = switch (request.action) {
        .Compilation => try compile(init, args[1..], stdout, stderr),
        .Help => help: {
            try usage(stdout);

            break :help true;
        },
        .RxEntry => try check.entry(init.io, allocator, init.gpa, request.path.?, request.project, stderr),
        .RxSources => try check.sources(init.io, allocator, args[2..], stderr),
        .RxEntryUsage => try invalid(stderr, "check-rx --entry requires one RX file and optional --project pkg.yaml\n"),
        .RxSourcesUsage => try invalid(stderr, "check-rx requires the complete set of ordinary RX module paths\n"),
        else => try packageCommand(init, request, args[2..], stdout, stderr),
    };

    if (!success) {
        try stderr.flush();

        std.process.exit(1);
    }
}

fn packageCommand(init: std.process.Init, request: anytype, args: []const []const u8, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !bool {
    const entry = rules.package_command;
    const constants = rules.toolchain_constants.@"zx.constants";
    const environment = init.environ_map;
    var arena = std.heap.ArenaAllocator.init(init.gpa);

    defer arena.deinit();

    const allocator = arena.allocator();
    var nonce: [16]u8 = undefined;
    const installing = request.action == .PackageInstall;

    if (installing) init.io.random(&nonce);

    const command = try rules.initial_package_command.executeIn(allocator, .{
        .request = request,
        .source = @import("bundle").index,
        .args = if (installing) args[1..] else args,
        .nonce = if (installing) &nonce else &.{},
        .limit = std.math.maxInt(usize),
        .cache_environment = .{
            .configured = environment.get(constants.cache_override),
            .xdg = environment.get(constants.xdg_cache),
            .home = environment.get(constants.user_home),
            .local_app_data = environment.get(constants.windows_cache),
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
        if (err == error.OutOfMemory) return err;

        const Failure = rules.package_command_failure.Input;
        var phase: @FieldType(Failure, "workspace_phase") = .Idle;

        inline for (@typeInfo(entry.zx_pending).@"struct".field_names) |field| {
            const store = @field(stores, field).*;

            if (comptime @hasField(@import("zx").facade.DerefOne(@TypeOf(store)), "workspace_operation")) phase = store.workspace_operation;
        }

        const message = try rules.package_command_failure.executeIn(allocator, .{ .command = command, .error_name = @errorName(err), .workspace_phase = phase });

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
            try stdout.writeAll(try rules.graph_presentation_row.executeIn(rows.allocator(), .{ .members = graph.members.?, .graph = graph.loaded, .index = index, .count = graph.row_count }));

            _ = rows.reset(.retain_capacity);
        }
    }

    return report.success;
}

fn compile(init: std.process.Init, args: []const []const u8, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !bool {
    const parsed = try rules.arguments.executeIn(init.arena.allocator(), .{
        .args = args,
        .maximum = std.math.maxInt(usize),
    });

    const options = parsed orelse {
        try usage(stderr);

        return false;
    };

    const backing = std.heap.smp_allocator;

    if (options.run) {
        try @import("cli/watch/interrupt.zig").run(init.io, backing, options, init.environ_map, stdout, stderr);
    } else if (options.watch) {
        try @import("cli/watch.zig").run(init.io, backing, options, init.environ_map, stdout, stderr);
    } else if (options.checking) {
        return @import("cli/loop_copy.zig").runCheck(init.io, backing, options, stderr);
    } else if ((options.formatting or options.linting) and !options.semantic_lint and !options.workspace_lint) {
        const ok = try @import("cli/lint/batch.zig").run(init.io, backing, options, init.environ_map, stdout, stderr);

        if (ok and options.warn_loop_copy) {
            try @import("cli/loop_copy.zig").reportForInputs(init.io, backing, options, stderr);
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

        if (result == .success and options.warn_loop_copy and (options.linting or (!options.formatting and !options.verifying and !options.fpga))) {
            try @import("cli/loop_copy.zig").reportForSource(init.io, backing, options.input, options.project, stderr);
        }

        return result == .success;
    }

    return true;
}

fn invalid(writer: *std.Io.Writer, message: []const u8) !bool {
    try writer.writeAll(message);

    return false;
}

fn usage(writer: *std.Io.Writer) std.Io.Writer.Error!void {
    try writer.writeAll(package_usage.manifest_usage ++ package_usage.init_usage ++ package_usage.install_usage);
    try writer.writeAll("zxc lint <source.zx|source.rx|pkg.yaml|pkg.lock.json> [--kind manifest|index|lock] [--warn-loop-copy]\nzxc lint <source.zx|source.rx|pkg.yaml> --semantic [--project pkg.yaml] [--warn-loop-copy]\nzxc check <source.zx|dir> [--project pkg.yaml] [--warn-loop-copy]\nzxc lint pkg.yaml --workspace\n");
    try writer.writeAll("Options for compile/build/verify/fpga: --no-cache --cache-stats\n");
    try writer.writeAll("build --watch --run [-- application arguments]: restart native app after successful builds; stdin closed, stdout/stderr inherited\n");
    try writer.writeAll("zxc verify <pkg.yaml> [--solver z3] [--out query.smt2]: verify all declared public modules\n");
    try writer.writeAll("RX Call/Loop/Task/If/Switch and pure Parallel Call/Task branches: zxc <module.rx> [--out output.zig] or zxc build <module.rx> --out program; app build options apply; lib publishing uses build pkg.yaml --mode lib --out directory or a source entry\n");
    try writer.writeAll(package_usage.index_usage);
    try writer.writeAll("zxc <source.zx> [--project pkg.yaml] [--out output.zig] [--solver z3]\nzxc build <source.zx> --out program [--mode app|lib] [--host process|node] [--node-lib file] [--result json|discard] [--watch [--run]] [--project pkg.yaml] [--asm program.s] [--target triple] [--cpu features] [--optimize mode] [--solver z3]\nzxc fpga <source.zx> --out kernel.sv [--project pkg.yaml] [--solver z3] [--clocked]\nzxc verify <source.zx> [--project pkg.yaml] [--solver z3] [--out query.smt2]\nzxc fmt <source.zx|source.rx|pkg.yaml> [--check | --write] [--kind manifest|index]\nzxc check-rx <module.rx> [module.rx ...]\nzxc check-rx --entry <module.rx|gateway.gateway.rx|state.store.rx> [--project pkg.yaml]\n");
}
