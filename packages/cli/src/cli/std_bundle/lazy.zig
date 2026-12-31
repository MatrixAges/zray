const std = @import("std");
const compiler = @import("compiler");

path: ?[]const u8 = null,
bytes: ?[]u8 = null,
toc: ?compiler.library.codec.BinaryToc = null,
stubs: []compiler.library.Export = &.{},
requested: std.ArrayList([]const u8) = .empty,
materialized: bool = false,
pub fn deinit(self: *@This(), allocator: std.mem.Allocator, raw: std.mem.Allocator) void {
    if (self.bytes) |b| raw.free(b);
    if (self.toc) |*t| t.deinit();

    allocator.free(self.stubs);
    self.requested.deinit(allocator);
}

pub fn addStub(self: *@This(), allocator: std.mem.Allocator, raw: std.mem.Allocator, io: std.Io, artifact: []const u8, name: []const u8, limit: usize) !*const compiler.library.Export {
    if (self.path) |p| if (!std.mem.eql(u8, p, artifact)) return error.ConflictingLibraryArtifact;

    if (self.toc == null) {
        self.bytes = try std.Io.Dir.cwd().readFileAlloc(io, artifact, raw, .limited(limit));
        self.toc = try compiler.library.codec.inspectBinary(allocator, self.bytes.?);
        self.path = artifact;
        self.stubs = try allocator.alloc(compiler.library.Export, self.toc.?.names.len);

        for (self.toc.?.names, self.toc.?.has_function, self.stubs) |n, h, *s| s.* = .{ .name = n, .path = n, .function = if (h) @fromBackingInt(0) else null, .types = &.{} };
    }

    const stub = for (self.stubs) |*s| { if (std.mem.eql(u8, s.name, name)) break s; } else return error.MissingPublicModule;

    for (self.requested.items) |r| if (std.mem.eql(u8, r, stub.name)) return stub;
    try self.requested.append(allocator, stub.name);

    return stub;
}

pub fn takeOrReadBytes(self: *@This(), raw: std.mem.Allocator, io: std.Io, artifact: []const u8, limit: usize) ![]u8 {
    const buf = self.bytes;

    self.bytes = null;

    return buf orelse std.Io.Dir.cwd().readFileAlloc(io, artifact, raw, .limited(limit));
}
