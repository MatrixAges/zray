const std = @import("std");
const arguments = @import("cli_source").package_install;
pub const Options = std.meta.Child(arguments.Output);
pub const usage = "zxc pkg install [pkg.yaml] [--index index.json] [--offline] [--frozen-lockfile]\n";
const rule = @import("cli_source").install_package;
const cache_constants = @import("cli_source").toolchain_constants.@"zx.constants";
const Inputs = @import("watch_inputs").Inputs;
const StoreHost = Inputs.StoreHost(rule, emptyStore);

fn workspaceError(host: *const StoreHost) ?anyerror {
    inline for (@typeInfo(rule.zx_pending).@"struct".field_names) |field| {
        const current = @field(host, field).*;

        if (comptime @hasField(std.meta.Child(@TypeOf(current)), "workspace_operation")) {
            return switch (current.workspace_operation) {
                .Idle => null,
                .Discovering => error.InvalidWorkspace,
                .Reviewing => error.WorkspaceChangedDuringInstall,
            };
        }
    }

    @compileError("Package publication review Store is missing");
}

fn emptyStore(comptime State: type) std.meta.Child(State) {
    const T = std.meta.Child(State);

    if (comptime @hasField(T, "identities")) {
        return .{
            .index = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} },
            .identities = &.{},
        };
    }

    if (comptime @hasField(T, "workspace_operation")) return .{ .workspace_operation = .Idle };
    if (comptime @hasField(T, "packages")) return .{ .packages = &.{}, .dependencies = &.{} };

    return @import("project.zig").initialWorkspaceStore(State);
}

pub fn run(io: std.Io, allocator: std.mem.Allocator, args: []const []const u8, environment: *const std.process.Environ.Map, output: *std.Io.Writer, errors: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const options = try arguments.executeIn(temporary, args);

    if (!options.valid) {
        try errors.writeAll(usage);

        return false;
    }

    const result = install(io, temporary, options.*, environment) catch |err| {
        if (err == error.OutOfMemory) return err;
        try errors.print("{s}: install: {s}\n", .{ options.path, @errorName(err) });

        return false;
    };

    const name = result.error_name orelse switch (result.status) {
        .Installed => {
            try output.print("Installed {d} packages; pkg.lock.json is up to date.\n", .{result.count.?});

            return true;
        },
        .CacheUnavailable => @tagName(result.cache_error.?),
        .ArchiveRequired => unreachable,
        .InstalledManifestMissing => "FileNotFound",
        else => @tagName(result.status),
    };

    try errors.print("{s}: install: {s}\n", .{ options.path, name });

    return false;
}

fn install(io: std.Io, allocator: std.mem.Allocator, options: Options, environment: *const std.process.Environ.Map) !rule.Output {
    var store = try StoreHost.init(allocator, null);

    return rule.executeIn(allocator, &.{
        .options = &options,
        .embedded_index = @import("bundle").index,
        .limit = std.math.maxInt(usize),
        .cache_environment = &.{
            .configured = environment.get(cache_constants.cache_override),
            .xdg = environment.get(cache_constants.xdg_cache),
            .home = environment.get(cache_constants.user_home),
            .local_app_data = environment.get(cache_constants.windows_cache),
        },
    }, &store, io) catch |err| {
        if (err != error.OutOfMemory) {
            if (workspaceError(&store)) |cause| return cause;
        }

        return err;
    };
}
