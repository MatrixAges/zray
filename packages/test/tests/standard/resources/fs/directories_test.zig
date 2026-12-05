const std = @import("std");
const f = @import("fixture.zig");

test "fs recursive mkdir creates parents and accepts existing directories" {
    var fixture = try f.init();

    defer fixture.deinit();

    const path = try fixture.path("one/two/three");

    try f.fs.mkdir(f.io, &.{ .path = path, .recursive = true });
    try f.fs.mkdir(f.io, &.{ .path = path, .recursive = true });

    const actual = try fixture.temporary.dir.statFile(f.io, "one/two/three", .{});

    try std.testing.expectEqual(.directory, actual.kind);
}

test "fs nonrecursive mkdir reports duplicate and missing parent errors" {
    var fixture = try f.init();

    defer fixture.deinit();

    const path = try fixture.path("one");

    try f.fs.mkdir(f.io, &.{ .path = path, .recursive = false });
    try std.testing.expectError(error.PathAlreadyExists, f.fs.mkdir(f.io, &.{ .path = path, .recursive = false }));
    try std.testing.expectError(error.FileNotFound, f.fs.mkdir(f.io, &.{ .path = try fixture.path("missing/child"), .recursive = false }));
    try fixture.expectMissing("missing");
}

test "fs readdir returns empty without dot entries" {
    var fixture = try f.init();

    defer fixture.deinit();

    const names = try f.fs.readdir(f.allocator, f.io, fixture.root);

    defer f.freeNames(f.allocator, names);

    try std.testing.expectEqual(@as(usize, 0), names.len);
}

test "fs readdir returns owned file directory and hidden names without ordering assumptions" {
    var fixture = try f.init();

    defer fixture.deinit();

    try fixture.write("alpha", "a");
    try fixture.write("文件 🌿", "b");
    try fixture.write(".hidden", "c");
    try fixture.temporary.dir.createDir(f.io, "directory", .default_dir);

    const names = try f.fs.readdir(f.allocator, f.io, fixture.root);

    defer f.freeNames(f.allocator, names);

    try fixture.temporary.dir.deleteFile(f.io, "alpha");
    try fixture.temporary.dir.deleteFile(f.io, "文件 🌿");
    try fixture.temporary.dir.deleteFile(f.io, ".hidden");
    try fixture.temporary.dir.deleteDir(f.io, "directory");
    try std.testing.expectEqual(@as(usize, 4), names.len);

    for ([_][]const u8{ "alpha", "文件 🌿", ".hidden", "directory" }) |expected| {
        var count: usize = 0;

        for (names) |name| {
            if (std.mem.eql(u8, name, expected)) count += 1;
        }

        try std.testing.expectEqual(@as(usize, 1), count);
    }
}

test "fs rmdir refuses nonempty directories and removes empty directories" {
    var fixture = try f.init();

    defer fixture.deinit();

    try fixture.temporary.dir.createDir(f.io, "directory", .default_dir);
    try fixture.write("directory/data", "keep");

    const path = try fixture.path("directory");

    try std.testing.expectError(error.DirNotEmpty, f.fs.rmdir(f.io, path));
    try fixture.expectContent("directory/data", "keep");
    try fixture.temporary.dir.deleteFile(f.io, "directory/data");
    try f.fs.rmdir(f.io, path);
    try fixture.expectMissing("directory");
}

test "fs missing directory enumeration and removal preserve missing state" {
    var fixture = try f.init();

    defer fixture.deinit();

    const path = try fixture.path("missing");

    try std.testing.expectError(error.FileNotFound, f.fs.readdir(f.allocator, f.io, path));
    try std.testing.expectError(error.FileNotFound, f.fs.rmdir(f.io, path));
    try fixture.expectMissing("missing");
}

test "fs mkdtemp creates unique directories with CSPRNG hex suffix and validates prefix" {
    var fixture = try f.init();

    defer fixture.deinit();

    const prefix = try fixture.path("tmp-");
    const first = try f.fs.mkdtemp(f.allocator, f.io, prefix);

    defer f.allocator.free(first);

    const second = try f.fs.mkdtemp(f.allocator, f.io, prefix);

    defer f.allocator.free(second);

    try std.testing.expect(std.mem.startsWith(u8, first, prefix));
    try std.testing.expect(std.mem.startsWith(u8, second, prefix));
    try std.testing.expectEqual(prefix.len + 12, first.len);
    try std.testing.expectEqual(prefix.len + 12, second.len);
    try std.testing.expect(!std.mem.eql(u8, first, second));

    for (first[prefix.len..]) |ch| {
        try std.testing.expect((ch >= '0' and ch <= '9') or (ch >= 'a' and ch <= 'f'));
    }

    const stat_first = try std.Io.Dir.cwd().statFile(f.io, first, .{});

    try std.testing.expectEqual(.directory, stat_first.kind);
    try std.testing.expectError(error.FileNotFound, f.fs.mkdtemp(f.allocator, f.io, try fixture.path("missing/prefix-")));
    try std.testing.expectError(error.InvalidPath, f.fs.mkdtemp(f.allocator, f.io, "bad\x00prefix-"));
    try std.testing.expectError(error.InvalidUtf8, f.fs.mkdtemp(f.allocator, f.io, "bad\xffprefix-"));
}

test "fs readdirMetadataBytes lists entries with metadata" {
    var fixture = try f.init();

    defer fixture.deinit();

    try fixture.write("alpha", "hello");
    try fixture.temporary.dir.createDir(f.io, "sub", .default_dir);

    const entries = try f.fs.readdirMetadataBytes(f.allocator, f.io, fixture.root);

    defer {
        for (entries) |entry| {
            if (entry.mtime_ns) |modified| f.allocator.destroy(modified);

            if (comptime @hasField(@TypeOf(entry.*), "ctime_ns")) {
                if (entry.ctime_ns) |changed| f.allocator.destroy(changed);
            }

            f.allocator.free(entry.name);
            f.allocator.destroy(entry);
        }

        f.allocator.free(entries);
    }

    try std.testing.expectEqual(@as(usize, 2), entries.len);

    var found_alpha = false;
    var found_sub = false;

    for (entries) |entry| {
        if (std.mem.eql(u8, entry.name, "alpha")) {
            found_alpha = true;

            try std.testing.expectEqual(f.fs.Kind.File, entry.kind);
            try std.testing.expectEqual(@as(?u64, 5), entry.size);
        } else if (std.mem.eql(u8, entry.name, "sub")) {
            found_sub = true;

            try std.testing.expectEqual(f.fs.Kind.Directory, entry.kind);
        }
    }

    try std.testing.expect(found_alpha);
    try std.testing.expect(found_sub);
}
