const std = @import("std");
const compiler = @import("compiler");
const resolve = compiler.project.compiled.resolve;
const Inputs = @import("watch_inputs").Inputs;
const Self = @This();
const codec = compiler.library.codec;
const constants = @import("cli_source").cli_constants.@"zx.constants";
const raw = std.heap.smp_allocator;

allocator: std.mem.Allocator,
libraries: std.ArrayList(compiler.project.compiled.Library) = .empty,
owned: std.ArrayList(compiler.library.codec.Indexed) = .empty,
std_bundle: @import("../std_bundle/lazy.zig") = .{},
failure_path: ?[]const u8 = null,
pub fn deinit(self: *Self) void {
    for (self.owned.items) |*entry| entry.library.deinit();

    self.std_bundle.deinit(self.allocator, raw);
    self.owned.deinit(self.allocator);
    self.libraries.deinit(self.allocator);

    self.* = undefined;
}

pub fn add(self: *Self, io: std.Io, target: compiler.project.compiled.Target, project: compiler.project.Options, inputs: ?*Inputs) !*const compiler.library.Export {
    self.failure_path = null;
    errdefer self.failure_path = target.artifact;

    if (std.mem.eql(u8, target.instance, @import("../std_bundle/root.zig").instance)) {
        return self.std_bundle.addStub(self.allocator, raw, io, target.artifact, target.name, constants.library_artifact_limit);
    }

    switch (resolve.cached(self.libraries.items, target)) {
        .found => |index| return requireExport(&self.owned.items[index], target.name),
        .conflict => return error.ConflictingLibraryArtifact,
        .missing => {},
    }

    const bytes = try readArtifact(.{ .io = io, .path = target.artifact, .scopes = project.package_scopes, .inputs = inputs });

    defer raw.free(bytes);

    var decoded = try codec.decodeIndexed(self.allocator, bytes);

    errdefer decoded.library.deinit();

    const exported = try requireExport(&decoded, target.name);

    try self.appendDecoded(target.instance, target.artifact, decoded, null);

    return exported;
}

pub fn materializeSystemSlice(self: *Self, io: std.Io, instance_name: []const u8, artifact_path: []const u8, selected: []const []const u8) !void {
    if (self.std_bundle.path) |p| if (!std.mem.eql(u8, p, artifact_path)) return error.ConflictingLibraryArtifact;

    const existing = switch (resolve.cached(self.libraries.items, .{ .instance = instance_name, .artifact = artifact_path, .name = "" })) {
        .found => |idx| idx,
        .conflict => return error.ConflictingLibraryArtifact,
        .missing => null,
    };

    if (existing) |idx| {
        const exps = self.libraries.items[idx].exports;

        for (selected) |spec| if (for (exps) |e| { if (std.mem.eql(u8, e.name, spec)) break false; } else true) break else return;
    }

    const bytes = try self.std_bundle.takeOrReadBytes(raw, io, artifact_path, constants.library_artifact_limit);

    defer raw.free(bytes);

    var sliced = try codec.decodeBinarySlice(self.allocator, bytes, selected);

    errdefer sliced.library.deinit();

    if (existing) |idx| {
        self.owned.items[idx].library.deinit();

        self.owned.items[idx] = .{ .library = sliced.library, .names = .{} };
        self.libraries.items[idx] = .{ .instance = instance_name, .artifact = artifact_path, .program = sliced.library.program, .exports = sliced.library.exports, .nominal_types = sliced.library.nominal_types, .store_initializers = sliced.library.store_initializers, .prevalidated = true, .content_digest = sliced.content_digest };
    } else try self.appendDecoded(instance_name, artifact_path, .{ .library = sliced.library, .names = .{} }, sliced.content_digest);

    self.std_bundle.materialized = true;
}

fn appendDecoded(self: *Self, instance: []const u8, artifact: []const u8, decoded: codec.Indexed, digest: ?[32]u8) !void {
    const library = &decoded.library;

    try self.libraries.ensureUnusedCapacity(self.allocator, 1);
    try self.owned.append(self.allocator, decoded);

    self.libraries.appendAssumeCapacity(.{ .instance = instance, .artifact = artifact, .program = library.program, .exports = library.exports, .nominal_types = library.nominal_types, .store_initializers = library.store_initializers, .prevalidated = true, .content_digest = digest });
}

fn requireExport(decoded: *const compiler.library.codec.Indexed, name: []const u8) error{MissingPublicModule}!*const compiler.library.Export {
    const exports = decoded.library.exports;

    const index = if (decoded.names.storage.len == 0 and exports.len > 1)
        for (exports, 0..) |exp, i| { if (std.mem.eql(u8, exp.name, name)) break i; } else null

    else
        decoded.names.find(exports, name);

    return &exports[index orelse return error.MissingPublicModule];
}

pub const ArtifactRequest = struct {
    io: std.Io,
    path: []const u8,
    scopes: []const compiler.project.PackageScope,
    inputs: ?*Inputs,
    skip_scope_check: bool = false,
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

    if (!request.skip_scope_check) {
        if (request.inputs) |observed| try observed.add(request.io, path);
        try @import("../../package/project.zig").validateWithInputs(request.io, paths.allocator(), path, request.scopes, request.inputs);
    }

    const bytes = try std.Io.Dir.cwd().readFileAlloc(request.io, path, raw, .limited(constants.library_artifact_limit));

    errdefer raw.free(bytes);

    if (!request.skip_scope_check) if (request.inputs) |observed| try observed.record(request.io, path, bytes);

    return bytes;
}
