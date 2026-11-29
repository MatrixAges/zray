const std = @import("std");
const versions = @import("compiler").input_snapshot;
const layouts = @import("cli_abi").layouts.@"zig:snapshot_host";

pub fn failure(tag: u32) anyerror {
    const ErrorNumber = @TypeOf(@intFromError(error.OutOfMemory));

    return @errorFromInt(@as(ErrorNumber, @intCast(tag)));
}

fn classify(io: std.Io, path: []const u8, previous: ?*const layouts.VersionRequest) layouts.Classification {
    var info: layouts.Classification = .{ .kind = .Missing, .tag = 0, .unchanged = false, .failure = null };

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
    fact: layouts.Fact,
    reading: layouts.Reading,
    result: layouts.ObservationResult,
    directory: layouts.DirectoryRows = undefined,
    digest: [32]u8 = undefined,
};

const empty_result: layouts.ObservationResult = .{
    .kind = .Missing,
    .tag = 0,
    .unchanged = false,
    .failure = null,
    .reading = null,
    .entries = null,
    .started = null,
};

pub fn observe(allocator: std.mem.Allocator, io: std.Io, request: *const layouts.ObservationRequest) std.mem.Allocator.Error!*const layouts.ObservationResult {
    switch (request.operation) {
        .Classify => {
            const facts = classify(io, request.path.?, request.previous);
            const result = try allocator.create(layouts.ObservationResult);
            result.* = empty_result;
            result.kind = facts.kind;
            result.tag = facts.tag;
            result.unchanged = facts.unchanged;
            result.failure = facts.failure;

            return result;
        },
        .Clock => {
            if (!(request.enabled orelse false)) return &empty_result;

            const Clock = struct {
                result: layouts.ObservationResult,
                time: layouts.Timestamp,
            };

            const clock = try allocator.create(Clock);
            clock.time = timestamp(std.Io.Timestamp.now(io, .real).nanoseconds);
            clock.result = empty_result;
            clock.result.started = &clock.time;

            return &clock.result;
        },
        .Read => return readObservationContent(allocator, io, request),
    }
}

fn readObservationContent(allocator: std.mem.Allocator, io: std.Io, request: *const layouts.ObservationRequest) std.mem.Allocator.Error!*const layouts.ObservationResult {
    const result = try allocator.create(ReadResult);
    result.fact = .{ .kind = .Missing, .tag = 0, .digest = &.{}, .physical_path = "" };
    result.reading = .{ .fact = &result.fact, .verified = null };
    result.result = empty_result;
    result.result.reading = &result.reading;

    readContent(io, allocator, request, result) catch |err| {
        result.fact = .{ .kind = .Failed, .tag = @intFromError(err), .digest = &.{}, .physical_path = "" };
    };

    return &result.result;
}

fn readContent(io: std.Io, allocator: std.mem.Allocator, request: *const layouts.ObservationRequest, result: *ReadResult) !void {
    const path = request.path.?;

    if (request.directory orelse false) {
        result.directory = try directoryRows(io, allocator, path);

        result.fact = .{
            .kind = .Directory,
            .tag = 0,
            .digest = &.{},
            .physical_path = try physicalPath(io, allocator, path),
        };

        result.result.entries = &result.directory;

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

fn directoryRows(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !layouts.DirectoryRows {
    const directory = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });

    defer directory.close(io);

    var rows: std.MultiArrayList(struct { name: []const u8, tag: u8 }) = .empty;
    var iterator = directory.iterate();

    while (try iterator.next(io)) |entry| {
        try rows.append(allocator, .{
            .name = try allocator.dupe(u8, entry.name),
            .tag = @backingInt(entry.kind),
        });
    }

    return .{
        .names = rows.items(.name),
        .tags = rows.items(.tag),
        .directory_tag = @backingInt(std.Io.File.Kind.directory),
    };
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
    modified: layouts.Timestamp,
    changed: layouts.Timestamp,
    read_at: layouts.Timestamp,
    view: layouts.FileVersion,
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
    pub fn set(self: *VersionFields, value: *const layouts.FileVersion) void {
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

fn versionFromFields(value: *const layouts.FileVersion) VerifiedFile {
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

pub fn timestamp(value: i96) layouts.Timestamp {
    const time = versions.timestamp(value);

    return .{ .high = time.high, .low = time.low };
}

fn nanos(value: *const layouts.Timestamp) i96 {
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

pub fn resolvePublicationPath(allocator: std.mem.Allocator, io: std.Io, path: []const u8, allow_missing: bool) ![]const u8 {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;

    const length = std.Io.Dir.cwd().realPathFile(io, path, &buffer) catch |err| {
        if (allow_missing and err == error.FileNotFound) return "";

        return err;
    };

    return allocator.dupe(u8, buffer[0..length]);
}

pub fn readPublicationFileKind(io: std.Io, path: []const u8) !@import("cli_abi").native.@"zig:publication_host".PublicationFileKind {
    const metadata = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return .Missing,
        inline else => |cause| return cause,
    };

    return switch (metadata.kind) {
        .file => .Regular,
        .sym_link => .Symlink,
        else => .Other,
    };
}
