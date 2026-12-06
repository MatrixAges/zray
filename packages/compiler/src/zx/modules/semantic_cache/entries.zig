const std = @import("std");
const zx = @import("zx");
const Artifact = @import("../artifact.zig");
const codec = @import("codec.zig");

pub const Entry = struct {
    dirty: bool = true,
    decoded: bool = false,
    native_admitted: bool = false,
    context_digest: [32]u8,
    result: Artifact.Result,
    pub fn digestView(self: *const Entry, comptime Layout: type) Layout {
        return .{
            .source = &self.result.value.source_digest,
            .context = &self.context_digest,
        };
    }
};

pub const Map = @import("../source_index.zig").Growing(*Entry);

pub fn deinit(allocator: std.mem.Allocator, entries: *Map) void {
    for (entries.keys.items, entries.values.items) |key, entry| {
        entry.result.deinit();
        allocator.destroy(entry);
        allocator.free(key);
    }

    entries.deinit(allocator);
}

pub fn get(entries: *const Map, path: []const u8, source_digest: [32]u8, context_digest: [32]u8) ?*const Artifact.Module {
    const entry = find(entries, path, &source_digest, &context_digest) orelse return null;

    return &entry.result.value;
}

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn find(entries: *const Map, path: []const u8, source_digest: *const [32]u8, context_digest: *const [32]u8) ?*Entry {
    const entry = entries.get(path) orelse return null;
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCacheLookup", "semantic_cache_lookup");
    const Input = rule.ValueInput;
    const candidate = entry.digestView(zx.facade.DerefOne(@typeInfo(@FieldType(Input, "candidate")).optional.child));
    const input: Input = .{ .candidate = ptrOrVal(@typeInfo(@FieldType(Input, "candidate")).optional.child, &candidate), .source = source_digest, .context = context_digest };
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return if (zx.columns.invoke(rule.executeCanonical, scratch.allocator(), &input) catch unreachable) entry else null;
}

pub fn put(allocator: std.mem.Allocator, entries: *Map, result: Artifact.Result, context_digest: [32]u8) std.mem.Allocator.Error!void {
    try install(allocator, entries, .{ .result = result, .context_digest = context_digest });
}

pub fn load(allocator: std.mem.Allocator, entries: *Map, bytes: []const u8, compiler_digest: [32]u8, expected: []const u8) codec.Error!void {
    var decoded = try codec.decodeForPath(allocator, bytes, compiler_digest, expected);

    errdefer decoded.result.deinit();

    try install(allocator, entries, .{
        .dirty = false,
        .decoded = true,
        .result = decoded.result,
        .context_digest = decoded.context_digest,
    });
}

pub const Pending = struct {
    allocator: std.mem.Allocator,
    entries: *Map,
    value: ?Entry = null,
    added: ?NewSlot = null,
    const NewSlot = struct { entry: *Entry, key: []const u8, bucket: usize };

    pub fn installView(self: *const Pending, comptime Layout: type, key: []const u8) Layout {
        return .{
            .key = key,
            .keys = self.entries.keys.items,
            .buckets = self.entries.buckets,
        };
    }

    pub fn cancel(self: *Pending) void {
        if (self.added) |added| {
            self.allocator.destroy(added.entry);
            self.allocator.free(added.key);
        }
    }

    pub fn stage(self: *Pending, previous: u64) std.mem.Allocator.Error!void {
        const path = self.value.?.result.value.path;
        const bucket = try self.entries.prepare(self.allocator, path, @intCast(previous));
        const key = try self.allocator.dupe(u8, path);

        errdefer self.allocator.free(key);

        const entry = try self.allocator.create(Entry);
        self.added = .{ .entry = entry, .key = key, .bucket = bucket };
    }
    pub fn commit(self: *Pending, replacement: ?u64) void {
        if (replacement) |row| {
            const entry = self.entries.values.items[@intCast(row)];

            entry.result.deinit();

            entry.* = self.value.?;
        } else {
            const added = self.added.?;

            added.entry.* = self.value.?;

            self.entries.append(added.bucket, added.key, added.entry);

            self.added = null;
        }

        self.value = null;
    }
};

fn install(allocator: std.mem.Allocator, entries: *Map, value: Entry) std.mem.Allocator.Error!void {
    var slot: Pending = .{ .allocator = allocator, .entries = entries, .value = value };
    const position = entries.position(value.result.value.path);
    const replacement: ?u64 = if (position.row) |row| row else null;

    if (replacement == null) try slot.stage(position.slot);

    slot.commit(replacement);
}
