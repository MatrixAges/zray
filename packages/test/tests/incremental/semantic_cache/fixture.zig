const std = @import("std");
pub const compiler = @import("compiler");
pub const source = @import("parse_fixture");
pub const Cache = compiler.project.SemanticCache;
pub const incompatible = "export type Input = bool\n export type Output = bool\n export default function (in: Input): Output { return in }";
pub const helper_local_type = "export type Input = u64\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n  const local = { value: in, offset: 2 }\n\n  return local.value + local.offset\n}\n";

pub fn run(allocator: std.mem.Allocator, cache: *Cache, helper: []const u8) !compiler.AnalysisResult {
    return runPair(allocator, cache, source.main, helper);
}

pub fn runPair(allocator: std.mem.Allocator, cache: *Cache, main: []const u8, helper: []const u8) !compiler.AnalysisResult {
    return compiler.project.analyzeIncremental(allocator, &.{
        .{ .path = "main.zx", .source = main },
        .{ .path = "helper.zx", .source = helper },
    }, .{ .entry = "main.zx", .root_dir = "/project" }, cache);
}

pub fn decodeCompiledLibrary(allocator: std.mem.Allocator, lib_source: []const u8) !compiler.library.Result {
    var analysis = try compiler.project.analyze(allocator, &.{.{ .path = "dep.zx", .source = lib_source }}, .{ .entry = "dep.zx", .root_dir = "/library" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);

    var linked = try compiler.library.link(allocator, &.{.{ .name = ".", .analysis = &analysis }});

    defer linked.deinit();

    const encoded = try compiler.library.codec.encode(allocator, &linked);

    defer allocator.free(encoded);

    return compiler.library.codec.decode(allocator, encoded);
}

pub fn check(result: compiler.AnalysisResult, increment: u64) !void {
    try source.check(result);
    try source.increment(result, increment);
}
