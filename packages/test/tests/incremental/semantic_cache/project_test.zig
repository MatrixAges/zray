const std = @import("std");
const f = @import("fixture.zig");

test "unchanged project reuses both semantic artifacts" {
    var cache = f.Cache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.run(std.testing.allocator, &cache, f.source.helper);

    defer first.deinit();

    try f.check(first, 1);
    try std.testing.expectEqual(@as(usize, 2), cache.analyzed);
    try std.testing.expectEqual(@as(usize, 0), cache.reused);

    var second = try f.run(std.testing.allocator, &cache, f.source.helper);

    defer second.deinit();

    try f.check(second, 1);
    try std.testing.expectEqual(@as(usize, 2), cache.analyzed);
    try std.testing.expectEqual(@as(usize, 2), cache.reused);
}

test "changed helper body preserves caller reuse but updates function IR" {
    var cache = f.Cache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.run(std.testing.allocator, &cache, f.source.helper);

    defer first.deinit();

    var second = try f.run(std.testing.allocator, &cache, f.source.changed);

    defer second.deinit();

    try f.check(first, 1);
    try f.check(second, 2);
    try std.testing.expectEqual(@as(usize, 3), cache.analyzed);
    try std.testing.expectEqual(@as(usize, 1), cache.reused);
}

test "incompatible dependency signature is diagnosed and repair reuses valid cache" {
    var cache = f.Cache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.run(std.testing.allocator, &cache, f.source.helper);

    defer first.deinit();

    var invalid = try f.run(std.testing.allocator, &cache, f.incompatible);

    defer invalid.deinit();

    try std.testing.expect(invalid.value == .diagnostic);
    try std.testing.expectEqual(.type_mismatch, invalid.value.diagnostic.code);
    try std.testing.expectEqual(@as(?usize, 0), invalid.value.diagnostic.source_index);
    try std.testing.expectEqual(@as(usize, 0), cache.reused);

    var repaired = try f.run(std.testing.allocator, &cache, f.source.helper);

    defer repaired.deinit();

    try f.check(repaired, 1);
    try std.testing.expectEqual(@as(usize, 2), cache.reused);
}

test "reordered sources and normalized paths retain semantic reuse" {
    var cache = f.Cache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.run(std.testing.allocator, &cache, f.source.helper);

    defer first.deinit();

    var second = try f.compiler.project.analyzeIncremental(std.testing.allocator, &.{
        .{ .path = "./helper.zx", .source = f.source.helper },
        .{ .path = "dir/../main.zx", .source = f.source.main },
    }, .{ .entry = "./main.zx", .root_dir = "/project/./" }, &cache);

    defer second.deinit();

    try f.check(second, 1);
    try std.testing.expectEqual(@as(usize, 2), cache.analyzed);
    try std.testing.expectEqual(@as(usize, 2), cache.reused);
}

test "cache hit result outlives replacement and cache destruction" {
    var result = block: {
        var cache = f.Cache.init(std.testing.allocator);

        defer cache.deinit();

        var first = try f.run(std.testing.allocator, &cache, f.source.helper);

        defer first.deinit();

        var hit = try f.run(std.testing.allocator, &cache, f.source.helper);

        errdefer hit.deinit();

        var changed = try f.run(std.testing.allocator, &cache, f.source.changed);

        defer changed.deinit();

        try f.check(changed, 2);

        break :block hit;
    };

    defer result.deinit();

    try f.check(result, 1);

    const generated = try f.compiler.zig.emit(std.testing.allocator, result.value.ir);

    defer std.testing.allocator.free(generated);

    try std.testing.expect(generated.len != 0);
}

test "BT-11: helper body and local type edits preserve interface_digest and caller reuse" {
    var cache = f.Cache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.run(std.testing.allocator, &cache, f.source.helper);

    defer first.deinit();

    try f.check(first, 1);

    const helper_before = cache.entries.get("/project/helper.zx").?;
    const main_before = cache.entries.get("/project/main.zx").?;
    const helper_iface_before = helper_before.result.value.interface_digest;
    const helper_body_before = helper_before.result.value.body_digest;
    const main_iface_before = main_before.result.value.interface_digest;
    const main_body_before = main_before.result.value.body_digest;

    try std.testing.expect(!std.mem.allEqual(u8, &helper_iface_before, 0));
    try std.testing.expect(!std.mem.allEqual(u8, &helper_body_before, 0));
    try std.testing.expect(!std.mem.allEqual(u8, &main_iface_before, 0));
    try std.testing.expect(!std.mem.allEqual(u8, &main_body_before, 0));

    var second = try f.run(std.testing.allocator, &cache, f.helper_local_type);

    defer second.deinit();

    try f.check(second, 2);
    try std.testing.expectEqual(@as(usize, 3), cache.analyzed);
    try std.testing.expectEqual(@as(usize, 1), cache.reused);

    const helper_after = cache.entries.get("/project/helper.zx").?;
    const main_after = cache.entries.get("/project/main.zx").?;

    try std.testing.expectEqualSlices(u8, &helper_iface_before, &helper_after.result.value.interface_digest);
    try std.testing.expect(!std.mem.eql(u8, &helper_body_before, &helper_after.result.value.body_digest));
    try std.testing.expectEqualSlices(u8, &main_iface_before, &main_after.result.value.interface_digest);
    try std.testing.expectEqualSlices(u8, &main_body_before, &main_after.result.value.body_digest);
}

test "BT-11: helper signature edit changes interface_digest" {
    var cache = f.Cache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.run(std.testing.allocator, &cache, f.source.helper);

    defer first.deinit();

    try f.check(first, 1);

    const helper_iface_before = cache.entries.get("/project/helper.zx").?.result.value.interface_digest;
    const main_u32 = "import helper from \"./helper\"\n\nexport type Input = u32\n\nexport type Output = u32\n\nexport default function (in: Input): Output {\n  return helper(in)\n}\n";
    const helper_u32 = "export type Input = u32\n\nexport type Output = u32\n\nexport default function (in: Input): Output {\n  return in + 1\n}\n";
    var second = try f.runPair(std.testing.allocator, &cache, main_u32, helper_u32);

    defer second.deinit();

    try f.check(second, 1);
    try std.testing.expectEqual(@as(usize, 0), cache.reused);

    const helper_iface_after = cache.entries.get("/project/helper.zx").?.result.value.interface_digest;

    try std.testing.expect(!std.mem.eql(u8, &helper_iface_before, &helper_iface_after));
}

test "BT-11: compiled library body-only edit keeps compiled_context_digest identical" {
    var lib1_res = try f.decodeCompiledLibrary(std.testing.allocator, "export type Input = u64\nexport type Output = u64\nexport default function (in: Input): Output { return in + 1 }\n");

    defer lib1_res.deinit();

    var lib2_res = try f.decodeCompiledLibrary(std.testing.allocator, "export type Input = u64\nexport type Output = u64\nexport default function (in: Input): Output { return in + 2 }\n");

    defer lib2_res.deinit();

    var lib3_res = try f.decodeCompiledLibrary(std.testing.allocator, "export type Input = u64\nexport type Output = u32\nexport default function (in: Input): Output { return 1 }\n");

    defer lib3_res.deinit();

    const lib1: f.compiler.project.compiled.Library = .{ .instance = "dep@1", .artifact = "dep.zxcir", .program = lib1_res.program, .exports = lib1_res.exports, .nominal_types = lib1_res.nominal_types, .store_initializers = lib1_res.store_initializers };
    const lib2: f.compiler.project.compiled.Library = .{ .instance = "dep@1", .artifact = "dep.zxcir", .program = lib2_res.program, .exports = lib2_res.exports, .nominal_types = lib2_res.nominal_types, .store_initializers = lib2_res.store_initializers };
    const lib3: f.compiler.project.compiled.Library = .{ .instance = "dep@1", .artifact = "dep.zxcir", .program = lib3_res.program, .exports = lib3_res.exports, .nominal_types = lib3_res.nominal_types, .store_initializers = lib3_res.store_initializers };
    const packages = [_]f.compiler.project.Package{.{ .specifier = "dep", .compiled = .{ .instance = "dep@1", .artifact = "dep.zxcir", .name = "." } }};
    const consumer = "import dep from \"dep\"\n\nexport type Input = u64\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n  return dep(in)\n}\n";
    const consumer_u32 = "import dep from \"dep\"\n\nexport type Input = u64\n\nexport type Output = u32\n\nexport default function (in: Input): Output {\n  return dep(in)\n}\n";
    var cache = f.Cache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.compiler.project.analyzeIncremental(std.testing.allocator, &.{.{ .path = "main.zx", .source = consumer }}, .{ .entry = "main.zx", .root_dir = "/project", .packages = &packages, .compiled_libraries = &.{lib1} }, &cache);

    defer first.deinit();

    try f.source.check(first);
    try std.testing.expectEqual(@as(usize, 1), cache.analyzed);
    try std.testing.expectEqual(@as(usize, 0), cache.reused);

    const digest1 = cache.entries.get("/project/main.zx").?.result.value.compiled_context_digest.?;
    var second = try f.compiler.project.analyzeIncremental(std.testing.allocator, &.{.{ .path = "main.zx", .source = consumer }}, .{ .entry = "main.zx", .root_dir = "/project", .packages = &packages, .compiled_libraries = &.{lib2} }, &cache);

    defer second.deinit();

    try f.source.check(second);
    try std.testing.expectEqual(@as(usize, 1), cache.analyzed);
    try std.testing.expectEqual(@as(usize, 1), cache.reused);

    var fresh_body = f.Cache.init(std.testing.allocator);

    defer fresh_body.deinit();

    var body_only = try f.compiler.project.analyzeIncremental(std.testing.allocator, &.{.{ .path = "main.zx", .source = consumer }}, .{ .entry = "main.zx", .root_dir = "/project", .packages = &packages, .compiled_libraries = &.{lib2} }, &fresh_body);

    defer body_only.deinit();

    try f.source.check(body_only);

    const digest2 = fresh_body.entries.get("/project/main.zx").?.result.value.compiled_context_digest.?;

    try std.testing.expectEqualSlices(u8, &digest1, &digest2);

    var fresh_sig = f.Cache.init(std.testing.allocator);

    defer fresh_sig.deinit();

    var sig_changed = try f.compiler.project.analyzeIncremental(std.testing.allocator, &.{.{ .path = "main.zx", .source = consumer_u32 }}, .{ .entry = "main.zx", .root_dir = "/project", .packages = &packages, .compiled_libraries = &.{lib3} }, &fresh_sig);

    defer sig_changed.deinit();

    try f.source.check(sig_changed);

    const digest3 = fresh_sig.entries.get("/project/main.zx").?.result.value.compiled_context_digest.?;

    try std.testing.expect(!std.mem.eql(u8, &digest1, &digest3));
}
