const std = @import("std");
const layouts = @import("cli_abi").layouts.@"zig:snapshot_host";

pub fn failure(tag: u32) anyerror {
    const ErrorNumber = @TypeOf(@intFromError(error.OutOfMemory));

    return @errorFromInt(@as(ErrorNumber, @intCast(tag)));
}

fn classify(io: std.Io, path: []const u8, started: ?layouts.Timestamp, follow_symlinks: bool) layouts.ObservationResult {
    var info = empty_result;

    const stat = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = follow_symlinks }) catch |err| {
        info.failure = @intFromError(err);
        info.missing_target = err == error.FileNotFound;
        info.missing_parent = err == error.NotDir;

        return info;
    };

    info.native_kind = @tagName(stat.kind);
    info.tag = @backingInt(stat.kind);

    if (stat.kind == .file) {
        if (started) |time| {
            var sample: VersionFields = undefined;

            sample.init(stat, time);

            info.after = sample.view;
        }
    }

    return info;
}

const empty_result: layouts.ObservationResult = .{
    .kind = .Missing,
    .native_kind = null,
    .tag = 0,
    .failure = null,
    .before = null,
    .after = null,
    .started = null,
    .physical_path = null,
    .missing_target = false,
    .missing_parent = false,
    .digest = &.{},
    .length = null,
};

pub fn observe(allocator: std.mem.Allocator, io: std.Io, request: layouts.ObservationRequest) anyerror!layouts.ObservationResult {
    switch (request.operation) {
        .Classify => return classify(io, request.path.?, request.started, request.follow_symlinks orelse true),
        .Clock => {
            var result = empty_result;

            result.started = timestamp(std.Io.Timestamp.now(io, .real).nanoseconds);

            return result;
        },
        .Read => return readObservationContent(allocator, io, request),
        .Resolve => {
            var result = empty_result;

            result.physical_path = physicalPath(io, allocator, request.path.?) catch |err| missing: {
                result.failure = @intFromError(err);
                result.missing_target = err == error.FileNotFound;
                result.missing_parent = err == error.NotDir;

                break :missing null;
            };

            return result;
        },
        .BoundedDigest => return scopedRead(allocator, io, request),
        .ReportFailure => {
            const err = failure(request.failure.?);

            if (request.preload == true and err != error.OutOfMemory) return empty_result;

            return err;
        },
    }
}

fn readObservationContent(allocator: std.mem.Allocator, io: std.Io, request: layouts.ObservationRequest) std.mem.Allocator.Error!layouts.ObservationResult {
    var result = empty_result;

    readContent(io, allocator, request, &result) catch |err| {
        result.failure = @intFromError(err);
    };

    return result;
}

fn readContent(io: std.Io, allocator: std.mem.Allocator, request: layouts.ObservationRequest, result: *layouts.ObservationResult) !void {
    const path = request.path.?;

    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return,
        else => return err,
    };

    defer file.close(io);

    const before = if (request.started != null) try file.stat(io) else undefined;
    const digest = try allocator.create([32]u8);
    digest.* = ((digestStream(io, file, std.math.maxInt(u64)) catch return error.ReadFailed).?).bytes;

    const physical = try physicalPath(io, allocator, path);

    if (request.started) |time| {
        const after = try file.stat(io);

        if (before.kind == .file and after.kind == .file) {
            var sample_before: VersionFields = undefined;
            var sample_after: VersionFields = undefined;

            sample_before.init(before, time);
            sample_after.init(after, time);

            result.before = sample_before.view;
            result.after = sample_after.view;
        }
    }

    result.kind = .File;
    result.digest = digest;
    result.physical_path = physical;
}

pub const VersionFields = struct {
    view: layouts.FileVersion,
    fn init(self: *VersionFields, stat: std.Io.File.Stat, read_at: layouts.Timestamp) void {
        self.set(.{
            .inode = stat.inode,
            .size = stat.size,
            .modified = timestamp(stat.mtime.nanoseconds),
            .changed = timestamp(stat.ctime.nanoseconds),
            .read_at = read_at,
        });
    }
    pub fn set(self: *VersionFields, value: layouts.FileVersion) void {
        self.view = value;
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

fn scopedRead(allocator: std.mem.Allocator, io: std.Io, request: layouts.ObservationRequest) !layouts.ObservationResult {
    const scope = request.file_scope.?;
    const path = request.path.?;
    const root = try std.Io.Dir.cwd().openDir(io, scope.root, .{ .follow_symlinks = false });

    defer root.close(io);

    const directory = try root.openDir(io, scope.directory.?, .{ .follow_symlinks = false });

    defer directory.close(io);

    if ((try directory.stat(io)).inode != scope.inode.?) return error.CorruptPackageStore;

    const file = try directory.openFile(io, path, .{ .follow_symlinks = false });

    defer file.close(io);

    const stat = try file.stat(io);
    const mode = if (comptime std.Io.File.Permissions.has_executable_bit) stat.permissions.toMode() & 0o100 != 0 else scope.executable.?;

    if (stat.kind != .file or mode != scope.executable.?) return empty_result;

    return digestObservation(allocator, io, file, scope.remaining);
}

fn digestObservation(allocator: std.mem.Allocator, io: std.Io, file: std.Io.File, maximum: u64) !layouts.ObservationResult {
    const digest = (try digestStream(io, file, maximum)) orelse return empty_result;
    const bytes = try allocator.create([32]u8);
    bytes.* = digest.bytes;

    var result = empty_result;
    result.digest = bytes;
    result.length = digest.length;

    return result;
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
