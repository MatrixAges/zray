//! The source files a resident generator read, with the metadata they were read under. A file whose inode, size and
//! modification and status-change times still match keeps its earlier text, the same bytes at the same address, so
//! later comparisons of unchanged sources are pointer checks. As in Zig's own cache, a match only counts once the
//! file's last change is older than the read by more than the clock's resolution could hide; a file changed close
//! to its read is read again. Replaced texts stay alive until `release`, since analyses may point into them.
const std = @import("std");
const zx = @import("zx");
const compiler = @import("compiler");
const snapshot = compiler.input_snapshot;
const versions = compiler.file_versions;
const Self = @This();

gpa: std.mem.Allocator,
entries: compiler.SourceIndex(Entry) = .empty,
replaced: std.ArrayList([]u8) = .empty,
transient: std.ArrayList(Transient) = .empty,
clock: versions.Clock = .{},
retained_bytes: usize = 0,
counters: versions.Counters = .{},
/// When non-null (one-shot builds), file texts and keys come from a page-backed arena freed after analysis.
text_arena: ?std.heap.ArenaAllocator = null,
extra_arenas: std.ArrayList(std.heap.ArenaAllocator) = .empty,
/// What vouches for a file's text: it is the same file, of the same size, unchanged since.
pub const Metadata = snapshot.Metadata;

const Entry = struct {
    metadata: Metadata,
    read: i96,
    text: []u8,
    digest: ?[32]u8 = null,
    borrow_mark: u64,
};

const Transient = struct { text: []u8, retention: versions.Retention };

pub fn deinit(self: *Self) void {
    self.endRequest();
    self.release();
    self.replaced.deinit(self.gpa);
    self.transient.deinit(self.gpa);

    if (self.text_arena) |*arena| {
        arena.deinit();

        self.text_arena = null;
    } else {
        for (self.entries.keys.items, self.entries.values.items) |key, entry| {
            self.gpa.free(key);
            self.gpa.free(entry.text);
        }
    }

    for (self.extra_arenas.items) |*arena| arena.deinit();

    self.extra_arenas.deinit(self.gpa);
    self.entries.deinit(self.gpa);
}

pub const Read = struct { key: []const u8, text: []const u8, version: Version };

pub fn readObserved(self: *Self, io: std.Io, directory: std.Io.Dir, path: []const u8, key: []const u8, borrowable: bool, known: ?Metadata) !Read {
    const found = self.entries.position(key);
    const previous = if (found.row) |row| &self.entries.values.items[row] else null;

    if (previous) |entry| {
        const observed = known orelse metadata(try directory.statFile(io, path, .{}));

        if (snapshot.residentMark(entry.metadata, observed, entry.read, .{
            .previous = entry.borrow_mark,
            .current = self.clock.current,
            .borrowable = borrowable,
        })) |mark| {
            entry.borrow_mark = mark;

            return readResult(self.entries.keys.items[found.row.?], entry.*);
        }
    }

    const started = std.Io.Timestamp.now(io, .real).nanoseconds;
    const file = try directory.openFile(io, path, .{});

    defer file.close(io);

    const stat = try file.stat(io);
    const text_alloc = if (self.text_arena) |*arena| arena.allocator() else self.gpa;
    const text = try text_alloc.alloc(u8, @intCast(stat.size));

    errdefer if (self.text_arena == null) self.gpa.free(text);

    if (try file.readPositionalAll(io, text, 0) != text.len) return error.FileChanged;

    const plan = versions.update(.{
        .previous = if (previous) |entry| .{ .text = entry.text, .mark = entry.borrow_mark } else null,
        .text = text,
        .borrowable = borrowable,
        .clock = self.clock,
        .counters = self.counters,
    });

    var observed: Entry = .{ .metadata = metadata(stat), .read = started, .text = text, .borrow_mark = plan.mark };

    const owned_key = if (previous) |entry| previous_key: {
        const stored_key = self.entries.keys.items[found.row.?];

        if (plan.reuse) {
            if (self.text_arena == null) self.gpa.free(text);

            observed.text = entry.text;
            observed.digest = entry.digest;
            entry.* = observed;

            return readResult(stored_key, observed);
        }

        const keep = plan.previous.?;

        if (keep.keep_on_abort) try self.replaced.ensureUnusedCapacity(self.gpa, plan.counters.abortable);

        try self.transient.append(self.gpa, .{ .text = entry.text, .retention = keep });

        entry.* = observed;

        break :previous_key stored_key;
    } else new_key: {
        const slot = try self.entries.prepare(self.gpa, key, found.slot);
        const stored_key = try text_alloc.dupe(u8, key);

        self.entries.append(slot, stored_key, observed);

        break :new_key stored_key;
    };

    self.counters = plan.counters;

    return readResult(owned_key, observed);
}

pub fn recordPreloaded(self: *Self, key: []const u8, text: []u8, stat_meta: Metadata, read_ns: i96, file_digest: [32]u8, borrowable: bool) !Read {
    const found = self.entries.position(key);
    const previous = if (found.row) |row| &self.entries.values.items[row] else null;

    const plan = versions.update(.{
        .previous = if (previous) |entry| .{ .text = entry.text, .mark = entry.borrow_mark } else null,
        .text = text,
        .borrowable = borrowable,
        .clock = self.clock,
        .counters = self.counters,
    });

    var observed: Entry = .{ .metadata = stat_meta, .read = read_ns, .text = text, .digest = file_digest, .borrow_mark = plan.mark };
    const text_alloc = if (self.text_arena) |*arena| arena.allocator() else self.gpa;

    const owned_key = if (previous) |entry| previous_key: {
        const stored_key = self.entries.keys.items[found.row.?];

        if (plan.reuse) {
            observed.text = entry.text;
            observed.digest = entry.digest orelse file_digest;
            entry.* = observed;

            return readResult(stored_key, observed);
        }

        const keep = plan.previous.?;

        if (keep.keep_on_abort) try self.replaced.ensureUnusedCapacity(self.gpa, plan.counters.abortable);

        try self.transient.append(self.gpa, .{ .text = entry.text, .retention = keep });

        entry.* = observed;

        break :previous_key stored_key;
    } else new_key: {
        const slot = try self.entries.prepare(self.gpa, key, found.slot);
        const stored_key = try text_alloc.dupe(u8, key);

        self.entries.append(slot, stored_key, observed);

        break :new_key stored_key;
    };

    self.counters = plan.counters;

    return readResult(owned_key, observed);
}

fn readResult(key: []const u8, entry: Entry) Read {
    return .{
        .key = key,
        .text = entry.text,
        .version = .{ .metadata = entry.metadata, .read = entry.read },
    };
}

pub fn metadata(stat: std.Io.File.Stat) Metadata {
    return .{ .inode = stat.inode, .size = stat.size, .mtime = stat.mtime.nanoseconds, .ctime = stat.ctime.nanoseconds };
}

pub const Version = struct { metadata: Metadata, read: i96 };

/// The Blake3 digest of `text`, remembered with the text `read` returned for `key` so an unchanged file is hashed once.
pub fn digest(self: *Self, key: []const u8, text: []const u8) [32]u8 {
    const entry = self.entries.getPtr(key) orelse return hash(text);

    switch (versions.digest(entry.text, text, entry.digest != null)) {
        .Hash => return hash(text),
        .Reuse => return entry.digest.?,
        .Save => entry.digest = hash(text),
    }

    return entry.digest.?;
}

pub fn hash(text: []const u8) [32]u8 {
    var result: [32]u8 = undefined;

    zx.simd.SimdBlake3.hash(text, &result);

    return result;
}

/// Frees the texts replaced since the last call.
pub fn release(self: *Self) void {
    if (self.text_arena == null) {
        for (self.replaced.items) |text| self.gpa.free(text);
    }

    self.replaced.clearRetainingCapacity();

    self.retained_bytes = 0;
    self.clock.published = 0;
}

pub fn reserveAnalysis(self: *Self) std.mem.Allocator.Error!void {
    try self.replaced.ensureUnusedCapacity(self.gpa, self.counters.publishable);
}

pub fn keepAnalysis(self: *Self) void {
    self.clock = versions.publishClock(self.clock.current);

    self.retire(true);
}

pub fn endRequest(self: *Self) void {
    self.retire(false);
}

fn retire(self: *Self, published: bool) void {
    const retired = versions.retire(self.transient.items, self.replaced.unusedCapacitySlice(), published);

    self.replaced.items.len += retired.count;
    self.retained_bytes += retired.bytes;

    for (self.transient.items) |previous| {
        if (self.text_arena == null) self.gpa.free(previous.text);
    }

    self.transient.clearRetainingCapacity();

    self.counters.publishable = 0;
    self.counters.abortable = 0;
}
