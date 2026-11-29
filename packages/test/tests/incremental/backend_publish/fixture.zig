const std = @import("std");
const api = @import("observed");
const Observed = api.Observed;
const Source = @import("cli_source");
const Native = @import("cli_abi").layouts.@"zig:native_build_host";
const Self = @This();
pub const Inputs = @import("observed").Inputs;
pub const Options = api.Options;
pub const Cache = Native.BackendCache;
const Dependencies = std.meta.Child(Source.backend_inputs.Output);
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

    const options = try Source.arguments.executeIn(owned, &.{
        .args = &.{ "build", input, "--out", output, "--asm", output_assembly },
        .maximum = std.math.maxInt(usize),
    }) orelse return error.InvalidFixtureOptions;

    return .{
        .temporary = temporary,
        .inputs = inputs,
        .arena = arena,
        .response = .{
            .status = .SuccessWithInputs,
            .paths = &.{ .rows = &.{}, .length = 0 },
            .digest = &@as([std.Build.Cache.bin_digest_len]u8, @splat(0)),
            .cached = false,
            .diagnostics = null,
        },
        .dependencies = .{ .complete = true, .new_inputs = false, .paths = &.{} },
        .binary = binary,
        .assembly = assembly,
        .options = options.*,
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

    const dependencies = try entry.executeIn(execution, &.{
        .registration = &self.inputs.context(),
        .roots = &.{ .cwd = cache.cwd, .local = cache.local, .global = cache.global, .library = library },
        .batches = &.{&.{
            .rows = self.response.paths.rows,
            .complete = self.response.status == .SuccessWithInputs,
        }},
    }, &store_host, io);

    const response: Native.ReceivedResponse = .{ .response = &self.response, .stderr = "" };
    const executable = if (self.response.status != .BackendFailed) try Observed.artifactName(io, owned, self.options) else null;

    const result = try Source.backend_observed_artifacts.executeIn(owned, &.{
        .observed = &.{ .response = &response, .dependencies = dependencies, .cache = &cache, .executable = executable },
        .separator = &.{std.fs.path.sep},
        .assembly = self.options.assembly != null,
    });

    self.dependencies = dependencies.*;
    self.binary = result.binary;
    self.assembly = result.assembly;
}

pub fn publish(self: *Self) !bool {
    return self.publishWith(allocator);
}

pub fn publishWith(self: *Self, gpa: std.mem.Allocator) !bool {
    return Observed.publish(io, gpa, &self.inputs, self.options, .{
        .response = .{ .response = self.response },
        .dependencies = self.dependencies,
        .binary = self.binary,
        .assembly = self.assembly,
    }, null);
}

pub fn expectOutputs(self: *Self, binary: []const u8, assembly: []const u8) !void {
    for ([_][]const u8{ "output", "output.s" }, [_][]const u8{ binary, assembly }) |path, expected| {
        const actual = try self.temporary.dir.readFileAlloc(io, path, allocator, .limited(1024));

        defer allocator.free(actual);

        try std.testing.expectEqualStrings(expected, actual);
    }
}
