const std = @import("std");
const program = @import("program");

fn runCase(arena: *std.heap.ArenaAllocator, mode: []const u8, argv: []const []const u8) !program.Output {
    const raw = try program.execute(arena, .{
        .argv = argv,
        .mode = mode,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

test "std:cli parses subcommands, aliases, option kinds, short bundles, --no-flag, and tail" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = try runCase(&arena, "main", &.{
        "b",
        "-vf",
        "-j",
        "8",
        "--scale=1.5",
        "-D",
        "FOO=1",
        "-DBAR=2",
        "--target=release",
        "--no-color",
        "-odist/app",
        "--",
        "--extra",
        "tail.txt",
    });

    try std.testing.expectEqualStrings("Matched", out.tag);
    try std.testing.expectEqual(@as(u64, 1), out.cmd_id);
    try std.testing.expectEqualStrings("mytool build", out.cmd_path);
    try std.testing.expect(out.verbose);
    try std.testing.expect(out.force);
    try std.testing.expect(!out.color);
    try std.testing.expectEqual(@as(i64, 8), out.jobs);
    try std.testing.expectEqual(@as(f64, 1.5), out.scale);
    try std.testing.expectEqualStrings("release", out.target);
    try std.testing.expectEqualStrings("dist/app", out.out);
    try std.testing.expectEqual(@as(usize, 2), out.defines.len);
    try std.testing.expectEqualStrings("FOO=1", out.defines[0]);
    try std.testing.expectEqualStrings("BAR=2", out.defines[1]);
    try std.testing.expectEqual(@as(usize, 2), out.tail.len);
    try std.testing.expectEqualStrings("--extra", out.tail[0]);
    try std.testing.expectEqualStrings("tail.txt", out.tail[1]);
}

test "std:cli handles defaults, nested subcommands, root fallback, help, and version" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const def_out = try runCase(&arena, "main", &.{"build"});

    try std.testing.expectEqualStrings("Matched", def_out.tag);
    try std.testing.expectEqualStrings("debug", def_out.target);
    try std.testing.expect(def_out.color);

    const nested = try runCase(&arena, "main", &.{ "db", "migrate", "--up", "001.sql" });

    try std.testing.expectEqualStrings("Matched", nested.tag);
    try std.testing.expectEqual(@as(u64, 3), nested.cmd_id);
    try std.testing.expectEqualStrings("mytool db migrate", nested.cmd_path);
    try std.testing.expectEqual(@as(usize, 1), nested.positionals.len);
    try std.testing.expectEqualStrings("001.sql", nested.positionals[0]);

    const fb = try runCase(&arena, "root_fallback", &.{ "-o", "demo" });

    try std.testing.expectEqualStrings("Matched", fb.tag);
    try std.testing.expectEqual(@as(u64, 0), fb.cmd_id);
    try std.testing.expectEqualStrings("demo", fb.out);

    const fb_sub = try runCase(&arena, "root_fallback", &.{ "serve", "--jobs=8080" });

    try std.testing.expectEqualStrings("Matched", fb_sub.tag);
    try std.testing.expectEqual(@as(u64, 1), fb_sub.cmd_id);
    try std.testing.expectEqual(@as(i64, 8080), fb_sub.jobs);

    const help_sub = try runCase(&arena, "main", &.{ "build", "--help" });

    try std.testing.expectEqualStrings("Help", help_sub.tag);
    try std.testing.expectEqual(@as(u64, 1), help_sub.cmd_id);
    try std.testing.expect(std.mem.indexOf(u8, help_sub.text, "usage: mytool build [options]") != null);

    const ver = try runCase(&arena, "main", &.{"--version"});

    try std.testing.expectEqualStrings("Version", ver.tag);
    try std.testing.expectEqualStrings("1.2.3", ver.text);
}

test "std:cli enforces OptionRule constraints and Brocli invariants" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const conf = try runCase(&arena, "main", &.{ "build", "-q", "-v" });

    try std.testing.expectEqualStrings("Error", conf.tag);
    try std.testing.expectEqualStrings("Conflict", conf.error_kind);

    const req_dep = try runCase(&arena, "main", &.{ "build", "--emit" });

    try std.testing.expectEqualStrings("Error", req_dep.tag);
    try std.testing.expectEqualStrings("MissingDependency", req_dep.error_kind);

    const missing_req = try runCase(&arena, "main", &.{ "db", "migrate", "--up" });

    try std.testing.expectEqualStrings("Error", missing_req.tag);
    try std.testing.expectEqualStrings("MissingRequired", missing_req.error_kind);

    const one_of = try runCase(&arena, "main", &.{ "db", "migrate", "--up", "--down", "001.sql" });

    try std.testing.expectEqualStrings("Error", one_of.tag);
    try std.testing.expectEqualStrings("OneOfViolation", one_of.error_kind);

    const bad_enum = try runCase(&arena, "main", &.{ "build", "--target", "nightly" });

    try std.testing.expectEqualStrings("Error", bad_enum.tag);
    try std.testing.expectEqualStrings("InvalidEnum", bad_enum.error_kind);

    const bad_int = try runCase(&arena, "main", &.{ "build", "-j", "abc" });

    try std.testing.expectEqualStrings("Error", bad_int.tag);
    try std.testing.expectEqualStrings("InvalidInt", bad_int.error_kind);

    const invalid = try runCase(&arena, "invalid_schema", &.{});

    try std.testing.expectEqualStrings("Error", invalid.tag);
    try std.testing.expectEqualStrings("InvalidSchema", invalid.error_kind);
}

test "std:cli formatHelp, formatUsage, and commandsInfo render cleanly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const help = try runCase(&arena, "help_root", &.{});

    try std.testing.expect(std.mem.indexOf(u8, help.text, "mytool 1.2.3 - Demo build CLI") != null);
    try std.testing.expect(std.mem.indexOf(u8, help.text, "Commands:") != null);
    try std.testing.expect(std.mem.indexOf(u8, help.text, "build (aliases: b)") != null);

    const usage = try runCase(&arena, "usage_migrate", &.{});

    try std.testing.expectEqualStrings("usage: mytool db migrate [options] <SQL>", usage.text);

    const info = try runCase(&arena, "info", &.{});

    try std.testing.expectEqual(@as(u64, 4), info.cmd_id);
    try std.testing.expectEqualStrings("mytool db migrate", info.text);
}
