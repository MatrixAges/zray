const std = @import("std");
const layouts = @import("cli_abi").layouts.@"zig:snapshot_host";

pub fn failure(tag: u32) anyerror {
    const ErrorNumber = @TypeOf(@intFromError(error.OutOfMemory));

    return @errorFromInt(@as(ErrorNumber, @intCast(tag)));
}

fn classify(allocator: std.mem.Allocator, io: std.Io, path: []const u8, started: ?*const layouts.Timestamp, follow_symlinks: bool) !layouts.ObservationResult {
    var info = empty_result;

    const stat = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = follow_symlinks }) catch |err| {
        if (err == error.FileNotFound or (follow_symlinks and err == error.NotDir)) return info;

        info.failure = @intFromError(err);

        return info;
    };

    switch (stat.kind) {
        .file => {
            info.kind = .File;

            if (started) |time| {
                const sample = try allocator.create(VersionFields);

                sample.init(stat, time);

                info.after = &sample.view;
            }
        },
        .directory => info.kind = .Directory,
        else => |kind| {
            info.kind = if (!follow_symlinks and kind == .sym_link) .Symlink else .Other;
            info.tag = @backingInt(kind);
        },
    }

    return info;
}

const ReadResult = struct {
    fact: layouts.Fact,
    result: layouts.ObservationResult,
    directory: layouts.DirectoryRows = undefined,
    digest: [32]u8 = undefined,
};

const empty_result: layouts.ObservationResult = .{
    .kind = .Missing,
    .tag = 0,
    .failure = null,
    .before = null,
    .after = null,
    .fact = null,
    .entries = null,
    .started = null,
    .physical_path = null,
    .missing_target = false,
    .missing_parent = false,
    .digest = &.{},
};

pub fn observe(allocator: std.mem.Allocator, io: std.Io, request: *const layouts.ObservationRequest) anyerror!*const layouts.ObservationResult {
    switch (request.operation) {
        .Classify => {
            const result = try allocator.create(layouts.ObservationResult);

            result.* = try classify(allocator, io, request.path.?, request.started, request.follow_symlinks orelse true);

            return result;
        },
        .Clock => {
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
        .Resolve => {
            const result = try allocator.create(layouts.ObservationResult);
            result.* = empty_result;

            result.physical_path = physicalPath(io, allocator, request.path.?) catch |err| missing: {
                result.failure = @intFromError(err);
                result.missing_target = err == error.FileNotFound;
                result.missing_parent = err == error.NotDir;

                break :missing null;
            };

            return result;
        },
        .List => {
            const rows = try allocator.create(layouts.DirectoryRows);

            rows.* = try directoryRows(io, allocator, request.path.?);
            const result = try allocator.create(layouts.ObservationResult);
            result.* = empty_result;
            result.entries = rows;

            return result;
        },
        .Digest => {
            const file = try std.Io.Dir.cwd().openFile(io, request.path.?, .{ .allow_directory = @import("builtin").os.tag != .windows });

            defer file.close(io);

            const value = try allocator.create(struct { result: layouts.ObservationResult, bytes: [32]u8 });
            value.bytes = try digestFile(io, file);
            value.result = empty_result;
            value.result.digest = &value.bytes;

            return &value.result;
        },
        .Access => {
            std.Io.Dir.cwd().access(io, request.path.?, .{}) catch |err| {
                const result = try allocator.create(layouts.ObservationResult);
                result.* = empty_result;
                result.failure = @intFromError(err);
                result.missing_target = err == error.FileNotFound;

                return result;
            };

            return &empty_result;
        },
        .ReportFailure => {
            const err = failure(request.failure.?);

            if (request.preload == true and err != error.OutOfMemory) return &empty_result;

            return err;
        },
    }
}

fn readObservationContent(allocator: std.mem.Allocator, io: std.Io, request: *const layouts.ObservationRequest) std.mem.Allocator.Error!*const layouts.ObservationResult {
    const result = try allocator.create(ReadResult);
    result.fact = .{ .kind = .Missing, .tag = 0, .digest = &.{}, .physical_path = "" };
    result.result = empty_result;
    result.result.fact = &result.fact;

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
        const after = try file.stat(io);

        if (before.kind == .file and after.kind == .file) {
            const samples = try allocator.create([2]VersionFields);

            samples[0].init(before, time);
            samples[1].init(after, time);

            result.result.before = &samples[0].view;
            result.result.after = &samples[1].view;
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

pub const VersionFields = struct {
    modified: layouts.Timestamp,
    changed: layouts.Timestamp,
    read_at: layouts.Timestamp,
    view: layouts.FileVersion,
    fn init(self: *VersionFields, stat: std.Io.File.Stat, read_at: *const layouts.Timestamp) void {
        self.set(&.{
            .inode = stat.inode,
            .size = stat.size,
            .modified = &timestamp(stat.mtime.nanoseconds),
            .changed = &timestamp(stat.ctime.nanoseconds),
            .read_at = read_at,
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

pub fn timestamp(value: i96) layouts.Timestamp {
    const bits: u96 = @bitCast(value);

    return .{ .high = @as(u32, @truncate(bits >> 64)) ^ (1 << 31), .low = @truncate(bits) };
}

pub fn physicalPath(io: std.Io, allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try std.Io.Dir.cwd().realPathFile(io, path, &buffer);
    const resolved = buffer[0..length];

    return if (std.mem.eql(u8, resolved, path)) path else allocator.dupe(u8, resolved);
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
