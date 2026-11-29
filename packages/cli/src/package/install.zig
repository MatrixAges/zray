const std = @import("std");
const pkgs = @import("pkgs");
const arguments = @import("cli_source").package_install;
pub const Options = std.meta.Child(arguments.Output);
pub const usage = "zxc pkg install [pkg.yaml] [--index index.json] [--offline] [--frozen-lockfile]\n";
const rule = @import("cli_source").workflow;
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

fn execute(host: *StoreHost, io: std.Io, allocator: std.mem.Allocator, input: rule.Input) !rule.Output {
    return rule.executeIn(allocator, input, host, io) catch |err| {
        if (err != error.OutOfMemory) {
            if (workspaceError(host)) |cause| return cause;
        }

        return err;
    };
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

    const count = install(io, temporary, options.*, environment, errors) catch |err| {
        if (err == error.OutOfMemory) return err;

        try errors.print("{s}: install: {s}\n", .{ options.path, @errorName(err) });

        return false;
    } orelse return false;

    try output.print("Installed {d} packages; pkg.lock.json is up to date.\n", .{count});

    return true;
}

fn install(io: std.Io, allocator: std.mem.Allocator, options: Options, environment: *const std.process.Environ.Map, errors: *std.Io.Writer) !?usize {
    var store = try StoreHost.init(allocator, null);

    var request: std.meta.Child(rule.Input) = .{
        .resumed = null,
        .start = &.{
            .configuration = options.path,
            .index = options.index,
            .embedded_index = @import("bundle").index,
            .limit = std.math.maxInt(usize),
            .offline = options.offline,
            .cache_environment = &.{
                .configured = environment.get(cache_constants.cache_override),
                .xdg = environment.get(cache_constants.xdg_cache),
                .home = environment.get(cache_constants.user_home),
                .local_app_data = environment.get(cache_constants.windows_cache),
            },
            .maximum_edges = pkgs.Lock.maximum_dependencies,
            .maximum_packages = pkgs.Lock.maximum_packages,
            .frozen = options.frozen,
        },
    };

    var result = try execute(&store, io, allocator, &request);

    while (result.archive) |turn| {
        const next = turn.request;

        const directory = try @import("package_store").prepare(io, allocator, .{
            .version = next.release.version,
            .archive = next.source,
            .sha256 = next.release.sha256,
        }, next.root, next.fetch.cache, next.fetch.offline);

        request.resumed = &.{ .next = turn, .directory = directory };
        result = try execute(&store, io, allocator, &request);
    }

    if (result.error_name) |name| {
        try errors.print("{s}: install: {s}\n", .{ options.path, name });

        return null;
    }

    return switch (result.status) {
        .Installed => @as(usize, @intCast(result.count.?)),
        .CacheUnavailable => switch (result.cache_error.?) {
            .Ready => unreachable,
            inline else => |failure| @field(anyerror, @tagName(failure)),
        },
        .ArchiveRequired => unreachable,
        .InstalledManifestMissing => error.FileNotFound,
        inline else => |failure| @field(anyerror, @tagName(failure)),
    };
}
