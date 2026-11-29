const std = @import("std");
const pkgs = @import("pkgs");
const memory = @import("zx").memory;
const native_install = @import("cli_abi").layouts.@"zig:installation_host";
const arguments = @import("cli_source").package_install;
pub const Options = std.meta.Child(arguments.Output);
pub const usage = "zxc pkg install [pkg.yaml] [--index index.json] [--offline] [--frozen-lockfile]\n";
const rule = @import("cli_source").workflow;
const cache_constants = @import("cli_source").toolchain_constants.@"zx.constants";
const Pending = rule.zx_pending;

fn Store(comptime field: []const u8) type {
    return std.meta.Child(@FieldType(Pending, field));
}

const StoreHost = struct {
    store_0: *Store("store_0"),
    store_1: *Store("store_1"),
    store_2: *Store("store_2"),
    store_3: *Store("store_3"),
    store_4: *Store("store_4"),
    store_5: *Store("store_5"),
    pub fn commit(self: *StoreHost, pending: Pending) error{}!void {
        inline for (@typeInfo(Pending).@"struct".field_names) |field| {
            if (@field(pending, field)) |next| @field(self, field).* = next;
        }
    }

    fn workspaceError(self: *const StoreHost) ?anyerror {
        inline for (@typeInfo(Pending).@"struct".field_names) |field| {
            const current = @field(self, field).*;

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

    fn execute(self: *StoreHost, io: std.Io, allocator: std.mem.Allocator, input: rule.Input) !rule.Output {
        return rule.executeIn(allocator, input, self, io) catch |err| {
            if (err != error.OutOfMemory) {
                if (self.workspaceError()) |cause| return cause;
            }

            return err;
        };
    }
};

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

    return @import("workspace.zig").initialStore(State);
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

    const count = install(io, temporary, options.*, environment) catch |err| {
        if (err == error.OutOfMemory) return err;
        try errors.print("{s}: install: {s}\n", .{ options.path, @errorName(err) });

        return false;
    };

    try output.print("Installed {d} packages; pkg.lock.json is up to date.\n", .{count});

    return true;
}

fn install(io: std.Io, allocator: std.mem.Allocator, options: Options, environment: *const std.process.Environ.Map) !usize {
    var store_0: Store("store_0") = &emptyStore(Store("store_0"));
    var store_1: Store("store_1") = &emptyStore(Store("store_1"));
    var store_2: Store("store_2") = &emptyStore(Store("store_2"));
    var store_3: Store("store_3") = &emptyStore(Store("store_3"));
    var store_4: Store("store_4") = &emptyStore(Store("store_4"));
    var store_5: Store("store_5") = &emptyStore(Store("store_5"));

    var store: StoreHost = .{
        .store_0 = &store_0,
        .store_1 = &store_1,
        .store_2 = &store_2,
        .store_3 = &store_3,
        .store_4 = &store_4,
        .store_5 = &store_5,
    };

    var request: std.meta.Child(rule.Input) = .{
        .decoded = null,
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

    const initial = try store.execute(io, allocator, &request);

    const result = if (initial.registry) |registry| loaded: {
        const index = try std.json.parseFromSliceLeaky(pkgs.Index, allocator, registry.source, .{});
        const rows = try registryColumns(allocator, index, registry.options.limit);

        request.decoded = &.{
            .options = registry.options,
            .rows = rows,
            .format = index.format_version,
        };

        break :loaded try store.execute(io, allocator, &request);
    } else initial;

    return switch (result.status) {
        .Installed => @intCast(result.count.?),
        .CacheUnavailable => switch (result.cache_error.?) {
            .Ready => unreachable,
            inline else => |failure| @field(anyerror, @tagName(failure)),
        },
        .InvalidRegistry => switch (result.registry_error.?) {
            .Valid => unreachable,
            inline else => |failure| @field(anyerror, @tagName(failure)),
        },
        .RegistryRequired => unreachable,
        .InstalledManifestMissing => error.FileNotFound,
        inline else => |failure| @field(anyerror, @tagName(failure)),
    };
}

pub fn fetchArchive(allocator: std.mem.Allocator, io: std.Io, base: []const u8, cache: []const u8, offline: bool, source: []const u8, release: *const native_install.Release) ![]const u8 {
    return @import("package_store").prepare(io, allocator, .{
        .version = release.version,
        .archive = source,
        .sha256 = release.sha256,
    }, base, cache, offline);
}

pub fn registryColumns(allocator: std.mem.Allocator, index: pkgs.Index, limit: u64) !*const native_install.Registry {
    const packages = index.packages;

    const storage = try allocator.create(struct {
        names: memory.TextColumn,
        versions: memory.ListColumn,
        archives: memory.ListColumn,
        digests: memory.ListColumn,
        view: native_install.Registry,
    });

    storage.names = memory.borrowTextColumn("name", packages);
    storage.versions = memory.borrowListColumn([]const u8, "versions", "version", packages);
    storage.archives = memory.borrowListColumn([]const u8, "versions", "archive", packages);
    storage.digests = memory.borrowListColumn([]const u8, "versions", "sha256", packages);

    storage.view = .{
        .names = @ptrCast(&storage.names),
        .versions = @ptrCast(&storage.versions),
        .archives = @ptrCast(&storage.archives),
        .digests = @ptrCast(&storage.digests),
        .count = packages.len,
        .limit = limit,
    };

    return &storage.view;
}
