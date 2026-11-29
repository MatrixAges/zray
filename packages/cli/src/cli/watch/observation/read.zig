const std = @import("std");
const versions = @import("compiler").input_snapshot;
const storage = @import("storage.zig");

pub fn failure(tag: u32) anyerror {
    const ErrorNumber = @TypeOf(@intFromError(error.OutOfMemory));

    return @errorFromInt(@as(ErrorNumber, @intCast(tag)));
}

pub fn classify(allocator: std.mem.Allocator, io: std.Io, path: []const u8, previous: ?*const storage.VersionRequest) !*const storage.Classification {
    const info = try allocator.create(storage.Classification);
    info.* = .{ .kind = .Missing, .tag = 0, .unchanged = false, .failure = null };

    const stat = (statPath(io, path) catch |err| {
        info.failure = @intFromError(err);

        return info;
    }) orelse return info;

    switch (stat.kind) {
        .file => {
            info.kind = .File;

            if (previous) |request| {
                const verified = versionFromFields(request.previous);

                info.unchanged = matchesStat(verified, io, path, request.physical_path, stat) catch |err| matched: {
                    info.failure = @intFromError(err);

                    break :matched false;
                };
            }
        },
        .directory => info.kind = .Directory,
        else => |kind| {
            info.kind = .Other;
            info.tag = @backingInt(kind);
        },
    }

    return info;
}

const ReadResult = struct {
    fact: storage.Fact,
    reading: storage.Reading,
    digest: [32]u8 = undefined,
};

pub fn readObservationContent(allocator: std.mem.Allocator, io: std.Io, request: *const storage.ContentRequest) !*const storage.Reading {
    const result = try allocator.create(ReadResult);
    result.fact = .{ .kind = .Missing, .tag = 0, .digest = &.{}, .physical_path = "" };
    result.reading = .{ .fact = &result.fact, .verified = null };

    readContent(io, allocator, request, result) catch |err| {
        result.fact = .{ .kind = .Failed, .tag = @intFromError(err), .digest = &.{}, .physical_path = "" };
    };

    return &result.reading;
}

fn readContent(io: std.Io, allocator: std.mem.Allocator, request: *const storage.ContentRequest, result: *ReadResult) !void {
    const path = request.path;

    if (request.directory) {
        result.digest = try storage.directory.digest(io, allocator, path, request.directory_entries);

        result.fact = .{
            .kind = .Directory,
            .tag = 0,
            .digest = &result.digest,
            .physical_path = try physicalPath(io, allocator, path),
        };

        return;
    }

    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return,
        else => return err,
    };

    defer file.close(io);

    const before = if (request.started != null) try file.stat(io) else undefined;

    result.digest = digestFile(io, file) catch return error.ReadFailed;

    const physical = try physicalPath(io, allocator, path);

    if (request.started) |time| {
        const started = nanos(time);
        const after = try file.stat(io);
        const metadata = metadataOf(after);

        if (before.kind == .file and after.kind == .file and versions.residentMark(metadataOf(before), metadata, started, .{}) != null) {
            const verified = try allocator.create(VersionFields);

            verified.init(.{ .metadata = metadata, .read_at = started });

            result.reading.verified = &verified.view;
        }
    }

    result.fact = .{ .kind = .File, .tag = 0, .digest = &result.digest, .physical_path = physical };
}

const VerifiedFile = struct {
    metadata: versions.Metadata,
    read_at: i96,
};

fn matchesStat(verified: VerifiedFile, io: std.Io, path: []const u8, target: []const u8, stat: std.Io.File.Stat) !bool {
    if (versions.residentMark(verified.metadata, metadataOf(stat), verified.read_at, .{}) == null) return false;

    var resolved: [std.Io.Dir.max_path_bytes]u8 = undefined;

    const length = std.Io.Dir.cwd().realPathFile(io, path, &resolved) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return false,
        else => return err,
    };

    return std.mem.eql(u8, target, resolved[0..length]);
}

pub const VersionFields = struct {
    modified: storage.Timestamp,
    changed: storage.Timestamp,
    read_at: storage.Timestamp,
    view: storage.FileVersion,
    fn init(self: *VersionFields, value: VerifiedFile) void {
        const metadata = value.metadata;

        self.set(&.{
            .inode = metadata.inode,
            .size = metadata.size,
            .modified = &timestamp(metadata.mtime),
            .changed = &timestamp(metadata.ctime),
            .read_at = &timestamp(value.read_at),
        });
    }
    pub fn set(self: *VersionFields, value: *const storage.FileVersion) void {
        self.modified = value.modified.*;
        self.changed = value.changed.*;
        self.read_at = value.read_at.*;

        self.view = .{
            .inode = value.inode,
            .size = value.size,
            .modified = &self.modified,
            .changed = &self.changed,
            .read_at = &self.read_at,
        };
    }
};

fn versionFromFields(value: *const storage.FileVersion) VerifiedFile {
    return .{
        .metadata = .{
            .inode = value.inode,
            .size = value.size,
            .mtime = nanos(value.modified),
            .ctime = nanos(value.changed),
        },
        .read_at = nanos(value.read_at),
    };
}

pub fn timestamp(value: i96) storage.Timestamp {
    const time = versions.timestamp(value);

    return .{ .high = time.high, .low = time.low };
}

fn nanos(value: *const storage.Timestamp) i96 {
    const high: u32 = @bitCast(value.high);

    return @bitCast((@as(u96, high) << 64) | value.low);
}

pub fn physicalPath(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try std.Io.Dir.cwd().realPathFile(io, path, &buffer);
    const resolved = buffer[0..length];

    return if (std.mem.eql(u8, resolved, path)) path else allocator.dupe(u8, resolved);
}

pub fn statPath(io: std.Io, path: []const u8) !?std.Io.File.Stat {
    return std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => null,
        else => return err,
    };
}

pub fn metadataOf(stat: std.Io.File.Stat) versions.Metadata {
    return .{ .inode = stat.inode, .size = stat.size, .mtime = stat.mtime.nanoseconds, .ctime = stat.ctime.nanoseconds };
}

pub fn observationTime(allocator: std.mem.Allocator, io: std.Io, enabled: bool) std.mem.Allocator.Error!?*const storage.Timestamp {
    if (!enabled) return null;

    const started = try allocator.create(storage.Timestamp);

    started.* = timestamp(std.Io.Timestamp.now(io, .real).nanoseconds);

    return started;
}

pub fn digestFile(io: std.Io, file: std.Io.File) std.Io.File.Reader.Error![32]u8 {
    var buffer: [8192]u8 = undefined;
    var reader = file.reader(io, &buffer);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});

    while (true) {
        const chunk = reader.interface.peekGreedy(1) catch |err| switch (err) {
            error.EndOfStream => return hash.finalResult(),
            error.ReadFailed => return reader.err.?,
        };

        hash.update(chunk);
        reader.interface.tossBuffered();
    }
}
