const std = @import("std");
const compiler = @import("compiler");
const resolve = compiler.project.compiled.resolve;
const Inputs = @import("watch_inputs").Inputs;
const Self = @This();
const codec = compiler.library.codec;
const constants = @import("cli_source").compiled_artifact_constants.@"zx.constants";
const raw = std.heap.page_allocator;

allocator: std.mem.Allocator,
libraries: std.ArrayList(compiler.project.compiled.Library) = .empty,
owned: std.ArrayList(compiler.library.codec.Indexed) = .empty,
failure_path: ?[]const u8 = null,
pub fn deinit(self: *Self) void {
    for (self.owned.items) |*entry| entry.library.deinit();

    self.owned.deinit(self.allocator);
    self.libraries.deinit(self.allocator);

    self.* = undefined;
}

pub fn add(self: *Self, io: std.Io, target: compiler.project.compiled.Target, project: compiler.project.Options, inputs: ?*Inputs) !*const compiler.library.Export {
    self.failure_path = null;
    errdefer self.failure_path = target.artifact;

    switch (resolve.cached(self.libraries.items, target)) {
        .found => |index| return requireExport(&self.owned.items[index], target.name),
        .conflict => return error.ConflictingLibraryArtifact,
        .missing => {},
    }

    const bytes = try readArtifact(.{
        .io = io,
        .path = target.artifact,
        .scopes = project.package_scopes,
        .inputs = inputs,
    });

    defer raw.free(bytes);

    var decoded = try codec.decodeIndexed(self.allocator, bytes);

    errdefer decoded.library.deinit();

    const exported = try requireExport(&decoded, target.name);
    const library = &decoded.library;

    try self.libraries.ensureUnusedCapacity(self.allocator, 1);
    try self.owned.append(self.allocator, decoded);

    self.libraries.appendAssumeCapacity(.{ .instance = target.instance, .artifact = target.artifact, .program = library.program, .exports = library.exports, .nominal_types = library.nominal_types, .store_initializers = library.store_initializers });

    return exported;
}

fn requireExport(decoded: *const compiler.library.codec.Indexed, name: []const u8) error{MissingPublicModule}!*const compiler.library.Export {
    const exports = decoded.library.exports;
    const index = decoded.names.find(exports, name) orelse return error.MissingPublicModule;

    return &exports[index];
}

pub const ArtifactRequest = struct {
    io: std.Io,
    path: []const u8,
    scopes: []const compiler.project.PackageScope,
    inputs: ?*Inputs,
};

pub fn openArtifact(allocator: std.mem.Allocator, request: ArtifactRequest) !compiler.library.Result {
    const bytes = try readArtifact(request);

    defer raw.free(bytes);

    return codec.decode(allocator, bytes);
}

fn readArtifact(request: ArtifactRequest) ![]u8 {
    const path = request.path;
    var paths = std.heap.ArenaAllocator.init(raw);

    defer paths.deinit();

    if (request.inputs) |observed| try observed.add(request.io, path);
    try @import("../../package/project.zig").validateWithInputs(request.io, paths.allocator(), path, request.scopes, request.inputs);

    const bytes = try std.Io.Dir.cwd().readFileAlloc(request.io, path, raw, .limited(constants.artifact_limit));

    errdefer raw.free(bytes);

    if (request.inputs) |observed| try observed.record(request.io, path, bytes);

    return bytes;
}
