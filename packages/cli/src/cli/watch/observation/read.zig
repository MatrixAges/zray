const std = @import("std");
const layouts = @import("cli_abi").layouts.@"zig:snapshot_host";

pub fn failure(tag: u32) anyerror {
    const ErrorNumber = @TypeOf(@intFromError(error.OutOfMemory));

    return @errorFromInt(@as(ErrorNumber, @intCast(tag)));
}

fn classify(allocator: std.mem.Allocator, io: std.Io, path: []const u8, started: ?*const layouts.Timestamp, follow_symlinks: bool) !*const layouts.ObservationResult {
    const info = try newObservation(allocator);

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
    result: layouts.ObservationResult,
    digest: [32]u8 = undefined,
};

const empty_result: layouts.ObservationResult = .{
    .kind = .Missing,
    .tag = 0,
    .failure = null,
    .before = null,
    .after = null,
    .entries = null,
    .started = null,
    .physical_path = null,
    .missing_target = false,
    .missing_parent = false,
    .digest = &.{},
    .length = null,
    .text = null,
};

fn newObservation(allocator: std.mem.Allocator) std.mem.Allocator.Error!*layouts.ObservationResult {
    const result = try allocator.create(layouts.ObservationResult);
    result.* = empty_result;

    return result;
}

pub fn observe(allocator: std.mem.Allocator, io: std.Io, request: *const layouts.ObservationRequest) anyerror!*const layouts.ObservationResult {
    switch (request.operation) {
        .Classify => return classify(allocator, io, request.path.?, request.started, request.follow_symlinks orelse true),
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
            const result = try newObservation(allocator);

            result.physical_path = physicalPath(io, allocator, request.path.?) catch |err| missing: {
                result.failure = @intFromError(err);
                result.missing_target = err == error.FileNotFound;
                result.missing_parent = err == error.NotDir;

                break :missing null;
            };

            return result;
        },
        .List => {
            const result = try newObservation(allocator);

            result.entries = listDirectory(allocator, io, request.path.?) catch |err| failed: {
                result.failure = @intFromError(err);

                break :failed null;
            };

            return result;
        },
        .Digest => {
            const file = try std.Io.Dir.cwd().openFile(io, request.path.?, .{ .allow_directory = @import("builtin").os.tag != .windows });

            defer file.close(io);

            return digestObservation(allocator, io, file, std.math.maxInt(u64));
        },
        .BoundedDigest, .BoundedText => return scopedRead(allocator, io, request),
        .Access => {
            std.Io.Dir.cwd().access(io, request.path.?, .{}) catch |err| {
                const result = try newObservation(allocator);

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

    result.result = empty_result;

    readContent(io, allocator, request, result) catch |err| {
        result.result.failure = @intFromError(err);
    };

    return &result.result;
}

fn readContent(io: std.Io, allocator: std.mem.Allocator, request: *const layouts.ObservationRequest, result: *ReadResult) !void {
    const path = request.path.?;

    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return,
        else => return err,
    };

    defer file.close(io);

    const before = if (request.started != null) try file.stat(io) else undefined;

    result.digest = ((digestStream(io, file, std.math.maxInt(u64)) catch return error.ReadFailed).?).bytes;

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

    result.result.kind = .File;
    result.result.digest = &result.digest;
    result.result.physical_path = physical;
}

fn listDirectory(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !*const layouts.DirectoryRows {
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

    const view = try allocator.create(layouts.DirectoryRows);

    view.* = .{
        .names = rows.items(.name),
        .tags = rows.items(.tag),
        .directory_tag = @backingInt(std.Io.File.Kind.directory),
    };

    return view;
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

fn scopedRead(allocator: std.mem.Allocator, io: std.Io, request: *const layouts.ObservationRequest) !*const layouts.ObservationResult {
    const scope = request.file_scope.?;
    const path = request.path.?;

    const root = std.Io.Dir.cwd().openDir(io, scope.root, .{ .follow_symlinks = false }) catch |err| {
        if (scope.allow_missing == true and err == error.FileNotFound) return &empty_result;

        return err;
    };

    defer root.close(io);

    const directory = if (scope.directory) |subdir| try root.openDir(io, subdir, .{ .follow_symlinks = false }) else root;

    defer if (scope.directory != null) directory.close(io);

    if (scope.inode) |inode| {
        if ((try directory.stat(io)).inode != inode) return error.CorruptPackageStore;
    } else if ((try directory.statFile(io, path, .{ .follow_symlinks = false })).kind != .file) return &non_file;

    const file = try directory.openFile(io, path, .{ .follow_symlinks = false });

    defer file.close(io);

    if (request.operation == .BoundedText) {
        var buffer: [4096]u8 = undefined;
        var reader = file.reader(io, &buffer);
        const result = try newObservation(allocator);

        result.text = try reader.interface.allocRemaining(allocator, .limited64(scope.remaining));
        result.kind = .File;

        return result;
    }

    const stat = try file.stat(io);
    const mode = if (comptime std.Io.File.Permissions.has_executable_bit) stat.permissions.toMode() & 0o100 != 0 else scope.executable.?;

    if (stat.kind != .file or mode != scope.executable.?) return &empty_result;

    return digestObservation(allocator, io, file, scope.remaining);
}

const non_file = invalid: {
    var result = empty_result;
    result.kind = .Other;

    break :invalid result;
};

fn digestObservation(allocator: std.mem.Allocator, io: std.Io, file: std.Io.File, maximum: u64) !*const layouts.ObservationResult {
    const digest = (try digestStream(io, file, maximum)) orelse return &empty_result;
    const value = try allocator.create(ReadResult);

    value.* = .{ .result = empty_result, .digest = digest.bytes };
    value.result.digest = &value.digest;
    value.result.length = digest.length;

    return &value.result;
}

fn digestStream(io: std.Io, file: std.Io.File, maximum: u64) std.Io.File.Reader.Error!?struct { bytes: [32]u8, length: u64 } {
    var buffer: [8192]u8 = undefined;
    var reader = file.reader(io, &buffer);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var length: u64 = 0;

    while (true) {
        const chunk = reader.interface.peekGreedy(1) catch |err| switch (err) {
            error.EndOfStream => return .{ .bytes = hash.finalResult(), .length = length },
            error.ReadFailed => return reader.err.?,
        };

        if (chunk.len > maximum - length) return null;

        length += chunk.len;

        hash.update(chunk);
        reader.interface.tossBuffered();
    }
}
