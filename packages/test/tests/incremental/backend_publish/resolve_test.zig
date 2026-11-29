const std = @import("std");
const Fixture = @import("fixture.zig");
const io = std.testing.io;
const Prefix = std.zig.Server.Message.PathPrefix;

test "backend resolves all dependency prefixes and converges on repeated response" {
    var fixture = try Fixture.init();

    defer fixture.deinit();

    const allocator = fixture.arena.allocator();
    var roots: [4][]const u8 = undefined;

    for ([_][]const u8{ "cwd", "library", "local", "global" }, 0..) |name, index| {
        try fixture.temporary.dir.createDirPath(io, name);

        const file = try std.fs.path.join(allocator, &.{ name, "unit" });

        try fixture.temporary.dir.writeFile(io, .{ .sub_path = file, .data = name });

        roots[index] = try std.fs.path.join(allocator, &.{ fixture.root, name });
    }

    fixture.response.paths = &.{ .length = 4, .rows = &.{
        &.{ .kind = @backingInt(Prefix.cwd), .path = "unit" },
        &.{ .kind = @backingInt(Prefix.zig_lib), .path = "unit" },
        &.{ .kind = @backingInt(Prefix.local_cache), .path = "unit" },
        &.{ .kind = @backingInt(Prefix.global_cache), .path = "unit" },
    } };

    const cache: Fixture.Cache = .{ .cwd = roots[0], .local = roots[2], .global = roots[3] };

    for (0..2) |round| {
        try fixture.resolve(cache, roots[1]);
        try std.testing.expectEqual(round == 0, fixture.dependencies.new_inputs);
        try std.testing.expectEqual(@as(usize, 4), fixture.dependencies.paths.len);

        for (roots, fixture.dependencies.paths) |root, actual| {
            const expected = try std.fs.path.join(std.testing.allocator, &.{ root, "unit" });

            defer std.testing.allocator.free(expected);

            try std.testing.expectEqualStrings(expected, actual);
            try std.testing.expect(fixture.inputs.contains(actual));
        }
    }

    try std.testing.expectEqual(@as(usize, 5), (try fixture.inputs.paths(allocator)).len);
}

test "backend normalizes equivalent dependency paths without new inputs" {
    var fixture = try Fixture.init();

    defer fixture.deinit();

    fixture.response.paths = &.{ .length = 2, .rows = &.{ &.{ .kind = @backingInt(Prefix.cwd), .path = "input" }, &.{ .kind = @backingInt(Prefix.cwd), .path = "folder/../input" } } };

    const cache: Fixture.Cache = .{ .cwd = fixture.root, .local = fixture.root, .global = fixture.root };

    try fixture.resolve(cache, fixture.root);
    try std.testing.expect(!fixture.dependencies.new_inputs);
    try std.testing.expectEqual(@as(usize, 1), (try fixture.inputs.paths(fixture.arena.allocator())).len);
    try std.testing.expectEqualStrings(fixture.options.input, fixture.dependencies.paths[0]);
    try std.testing.expectEqualStrings(fixture.options.input, fixture.dependencies.paths[1]);
}

test "backend digest paths follow requested executable target and assembly option" {
    for ([_][]const u8{ "x86_64-linux", "x86_64-windows" }, [_][]const u8{ "application", "application.exe" }) |target, name| {
        var fixture = try Fixture.init();

        defer fixture.deinit();

        fixture.options.target = target;
        fixture.response.digest = &@as([std.Build.Cache.bin_digest_len]u8, @splat(0xa5));

        const cache: Fixture.Cache = .{ .cwd = fixture.root, .local = fixture.root, .global = fixture.root };

        try fixture.resolve(cache, fixture.root);

        const directory = "o/" ++ "a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5";
        const expected = try std.fs.path.join(std.testing.allocator, &.{ fixture.root, directory, name });

        defer std.testing.allocator.free(expected);

        const assembly = try std.fs.path.join(std.testing.allocator, &.{ fixture.root, directory, "application.s" });

        defer std.testing.allocator.free(assembly);

        try std.testing.expectEqualStrings(expected, fixture.binary.?);
        try std.testing.expectEqualStrings(assembly, fixture.assembly.?);

        fixture.options.assembly = null;

        try fixture.resolve(cache, fixture.root);
        try std.testing.expect(fixture.assembly == null);
        try std.testing.expectEqualStrings(expected, fixture.binary.?);
    }
}

test "backend failed response records dependencies without artifact paths" {
    var fixture = try Fixture.init();

    defer fixture.deinit();

    fixture.response.status = .BackendFailed;
    fixture.response.paths = &.{ .length = 1, .rows = &.{&.{ .kind = @backingInt(Prefix.cwd), .path = "input" }} };

    const cache: Fixture.Cache = .{ .cwd = fixture.root, .local = fixture.root, .global = fixture.root };

    try fixture.resolve(cache, fixture.root);
    try std.testing.expect(fixture.binary == null and fixture.assembly == null);
    try std.testing.expectEqualStrings(fixture.options.input, fixture.dependencies.paths[0]);
    try std.testing.expect(!try fixture.publish());
    try fixture.expectOutputs("old-bin", "old-asm");
}
