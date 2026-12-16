const std = @import("std");
const Source = @import("cli_source");
const Native = @import("cli_abi").layouts.@"zig:native_build_host";
const Self = @This();
pub const Inputs = @import("observed").Inputs;
const ParseResult = @typeInfo(@TypeOf(Source.cli_exports.arguments)).@"fn".return_type.?;
pub const Options = std.meta.Child(@FieldType(@typeInfo(ParseResult).error_union.payload, "options"));
pub const Cache = Native.BackendCache;
const Dependencies = Source.backend_inputs.Output;
const io = std.testing.io;
const allocator = std.testing.allocator;

temporary: std.testing.TmpDir,
inputs: Inputs,
arena: std.heap.ArenaAllocator,
response: Native.DecodedResponse,
dependencies: Dependencies,
binary: ?[]const u8,
assembly: ?[]const u8,
options: Options,
root: []const u8,
pub fn init() !Self {
    var temporary = std.testing.tmpDir(.{});

    errdefer temporary.cleanup();

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();
    const root = try temporary.dir.realPathFileAlloc(io, ".", owned);
    var inputs = try Inputs.init(io, allocator);

    errdefer inputs.deinit();

    for ([_][]const u8{ "input", "binary", "assembly", "output", "output.s" }, [_][]const u8{ "source", "new-bin", "new-asm", "old-bin", "old-asm" }) |name, data| {
        try temporary.dir.writeFile(io, .{ .sub_path = name, .data = data });
    }

    const input = try std.fs.path.join(owned, &.{ root, "input" });

    try inputs.add(io, input);

    const binary = try std.fs.path.join(owned, &.{ root, "binary" });
    const assembly = try std.fs.path.join(owned, &.{ root, "assembly" });
    const output = try std.fs.path.join(owned, &.{ root, "output" });
    const output_assembly = try std.fs.path.join(owned, &.{ root, "output.s" });

    const parsed = try Source.cli_exports.arguments(owned, .{
        .args = &.{ "build", input, "--out", output, "--asm", output_assembly },
        .maximum = std.math.maxInt(usize),
    });

    const options = parsed.options orelse return error.InvalidFixtureOptions;

    return .{
        .temporary = temporary,
        .inputs = inputs,
        .arena = arena,
        .response = .{
            .status = .SuccessWithInputs,
            .paths = .{ .rows = &.{}, .length = 0 },
            .digest = &@as([std.Build.Cache.bin_digest_len]u8, @splat(0)),
            .cached = false,
            .diagnostics = null,
        },
        .dependencies = .{ .complete = true, .new_inputs = false, .paths = &.{} },
        .binary = binary,
        .assembly = assembly,
        .options = options,
        .root = root,
    };
}

pub fn deinit(self: *Self) void {
    self.inputs.deinit();
    self.arena.deinit();
    self.temporary.cleanup();
}

pub fn resolve(self: *Self, cache: Cache, library: []const u8) !void {
    const owned = self.arena.allocator();
    const execution = Inputs.executionAllocator(&self.inputs, owned);
    const entry = Source.backend_inputs;
    var store_host = try Inputs.StoreHost(entry, null).init(execution, &self.inputs);

    const dependencies = try entry.executeIn(execution, .{
        .registration = self.inputs.context(),
        .roots = .{ .cwd = cache.cwd, .local = cache.local, .global = cache.global, .library = library },
        .batches = &.{.{
            .rows = self.response.paths.rows,
            .complete = self.response.status == .SuccessWithInputs,
        }},
    }, &store_host, io);

    const response: Native.ReceivedResponse = .{ .response = self.response, .stderr = "" };
    const executable = if (self.response.status != .BackendFailed) try artifactName(owned, self.options) else null;

    const result = try Source.watch_exports.backend_observed_artifacts(owned, &.{
        .observed = .{ .response = response, .dependencies = dependencies, .cache = cache, .executable = executable },
        .separator = &.{std.fs.path.sep},
        .assembly = self.options.assembly != null,
    });

    self.dependencies = dependencies;
    self.binary = result.binary;
    self.assembly = result.assembly;
}

fn artifactName(owned: std.mem.Allocator, options: Options) ![]const u8 {
    const query = if (options.target) |triple| try std.Target.Query.parse(.{ .arch_os_abi = triple }) else std.Target.Query{};
    const target = try std.zig.system.resolveTargetQuery(std.testing.io, query);

    return std.zig.binNameAlloc(owned, .{
        .root_name = "application",
        .cpu_arch = target.cpu.arch,
        .os_tag = target.os.tag,
        .ofmt = target.ofmt,
        .abi = target.abi,
        .output_mode = .Exe,
    });
}

pub fn publish(self: *Self) !bool {
    return self.publishWith(allocator);
}

pub fn publishWith(self: *Self, gpa: std.mem.Allocator) !bool {
    var arena = std.heap.ArenaAllocator.init(gpa);

    defer arena.deinit();

    const scratch = arena.allocator();
    var snapshot = try self.inputs.observed(gpa);

    defer snapshot.deinit();

    const paths = try Inputs.collectPaths(scratch, &self.inputs);

    const result = try Source.publish_observed_build.executeIn(scratch, .{
        .snapshot = .{ .rows = snapshot.entries, .consistent = snapshot.consistent },
        .inputs = .{ .cwd = self.inputs.cwd, .logical_inputs = paths.logical, .physical_inputs = paths.physical },
        .versioned = self.inputs.retain_versions,
        .succeeded = self.response.status != .BackendFailed,
        .complete = self.dependencies.complete,
        .new_inputs = self.dependencies.new_inputs,
        .binary_source = self.binary,
        .binary_target = self.options.output.?,
        .assembly_source = self.assembly,
        .assembly_target = self.options.assembly,
        .bindings = null,
    }, io);

    if (result.failure) |failure| return Inputs.observation.read.failure(failure);

    if (result.publication_error) |failure| return switch (failure) {
        inline else => |value| @field(anyerror, @tagName(value)),
    };

    return result.published;
}

pub fn expectOutputs(self: *Self, binary: []const u8, assembly: []const u8) !void {
    for ([_][]const u8{ "output", "output.s" }, [_][]const u8{ binary, assembly }) |path, expected| {
        const actual = try self.temporary.dir.readFileAlloc(io, path, allocator, .limited(1024));

        defer allocator.free(actual);

        try std.testing.expectEqualStrings(expected, actual);
    }
}
