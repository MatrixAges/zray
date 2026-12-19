const std = @import("std");
const program = @import("program");
const test_standard = @import("test_standard");
const Allocator = std.mem.Allocator;

pub const Parts = struct {
    root: []const u8,
    dir: []const u8,
    base: []const u8,
    ext: []const u8,
    name: []const u8,
};

pub const ResolveInput = struct {
    cwd: []const u8,
    paths: []const []const u8,
};

pub const RelativeInput = struct {
    cwd: []const u8,
    from: []const u8,
    to: []const u8,
};

fn invoke(
    arena: *std.heap.ArenaAllocator,
    windows: bool,
    op: u8,
    text: []const u8,
    cwd: []const u8,
    from: []const u8,
    to: []const u8,
    paths: []const []const u8,
    parts: Parts,
) !program.Output {
    const prior = test_standard.force_windows;

    test_standard.force_windows = windows;
    defer test_standard.force_windows = prior;

    const raw = try program.execute(arena, .{
        .op = op,
        .text = text,
        .cwd = cwd,
        .from = from,
        .to = to,
        .paths = paths,
        .parts = .{
            .root = parts.root,
            .dir = parts.dir,
            .base = parts.base,
            .ext = parts.ext,
            .name = parts.name,
        },
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

const empty_parts: Parts = .{ .root = "", .dir = "", .base = "", .ext = "", .name = "" };

pub fn Module(comptime windows: bool) type {
    return struct {
        pub fn isAbsolute(path: []const u8) bool {
            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

            defer arena.deinit();

            const out = invoke(&arena, windows, 0, path, "", "", "", &.{}, empty_parts) catch |err| @panic(@errorName(err));

            return out.flag;
        }
        pub fn basename(path: []const u8) []const u8 {
            const out = invoke(&staticArena, windows, 1, path, "", "", "", &.{}, empty_parts) catch |err| @panic(@errorName(err));

            return out.text;
        }
        pub fn dirname(path: []const u8) []const u8 {
            const out = invoke(&staticArena, windows, 2, path, "", "", "", &.{}, empty_parts) catch |err| @panic(@errorName(err));

            return out.text;
        }
        pub fn extname(path: []const u8) []const u8 {
            const out = invoke(&staticArena, windows, 3, path, "", "", "", &.{}, empty_parts) catch |err| @panic(@errorName(err));

            return out.text;
        }
        pub fn parse(allocator: Allocator, path: []const u8) !Parts {
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            const out = try invoke(&arena, windows, 4, path, "", "", "", &.{}, empty_parts);
            const root = try allocator.dupe(u8, out.parts.root);

            errdefer allocator.free(root);

            const dir = try allocator.dupe(u8, out.parts.dir);

            errdefer allocator.free(dir);

            const base = try allocator.dupe(u8, out.parts.base);

            errdefer allocator.free(base);

            const ext = try allocator.dupe(u8, out.parts.ext);

            errdefer allocator.free(ext);

            const name = try allocator.dupe(u8, out.parts.name);

            return .{ .root = root, .dir = dir, .base = base, .ext = ext, .name = name };
        }
        pub fn format(allocator: Allocator, parts: Parts) ![]u8 {
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            const out = try invoke(&arena, windows, 5, "", "", "", "", &.{}, parts);

            return allocator.dupe(u8, out.text);
        }
        pub fn normalize(allocator: Allocator, path: []const u8) ![]u8 {
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            const out = try invoke(&arena, windows, 6, path, "", "", "", &.{}, empty_parts);

            return allocator.dupe(u8, out.text);
        }
        pub fn join(allocator: Allocator, paths: []const []const u8) ![]u8 {
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            const out = try invoke(&arena, windows, 7, "", "", "", "", paths, empty_parts);

            return allocator.dupe(u8, out.text);
        }
        pub fn resolve(allocator: Allocator, input: ResolveInput) ![]u8 {
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            const out = try invoke(&arena, windows, 8, "", input.cwd, "", "", input.paths, empty_parts);

            return allocator.dupe(u8, out.text);
        }
        pub fn relative(allocator: Allocator, input: RelativeInput) ![]u8 {
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            const out = try invoke(&arena, windows, 9, "", input.cwd, input.from, input.to, &.{}, empty_parts);

            return allocator.dupe(u8, out.text);
        }
    };
}

var staticArena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
pub const Posix = Module(false);
pub const Win32 = Module(true);
