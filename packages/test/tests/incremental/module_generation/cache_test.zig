const std = @import("std");
const f = @import("fixture.zig");

test "only called helper gets an independent file and entry dependency" {
    var analysis = try f.analyze(std.testing.allocator, false);

    defer analysis.deinit();

    try std.testing.expectEqual(@as(usize, 2), analysis.value.ir.functions.count());

    var bundle = try f.compiler.zig.emitModules(std.testing.allocator, &analysis);

    defer bundle.deinit();

    try std.testing.expectEqual(@as(usize, 1), bundle.modules.len);
    try std.testing.expectEqual(@as(usize, 1), bundle.entry.imports.len);
    try std.testing.expectEqualStrings(bundle.modules[0].name, bundle.entry.imports[0]);
    try std.testing.expectEqual(@as(usize, 0), bundle.modules[0].imports.len);
    try std.testing.expect(std.mem.indexOf(u8, bundle.modules[0].source, "pub inline fn call") != null);
}

test "repeat generation reuses all three units and equals uncached output" {
    var cache = f.compiler.zig.GenerationCache.init(std.testing.allocator);

    defer cache.deinit();

    var analysis = try f.analyze(std.testing.allocator, false);

    defer analysis.deinit();

    var first = try f.compiler.zig.emitModulesCached(std.testing.allocator, &analysis, &cache);

    defer first.deinit();

    try std.testing.expectEqual(@as(usize, 3), cache.generated);
    try std.testing.expectEqual(@as(usize, 0), cache.reused);

    var second = try f.compiler.zig.emitModulesCached(std.testing.allocator, &analysis, &cache);

    defer second.deinit();

    var uncached = try f.compiler.zig.emitModules(std.testing.allocator, &analysis);

    defer uncached.deinit();

    try f.same(first, second);
    try f.same(second, uncached);
    try std.testing.expectEqual(@as(usize, 3), cache.generated);
    try std.testing.expectEqual(@as(usize, 3), cache.reused);
}

test "helper body edit regenerates only helper and retains its stable name" {
    var cache = f.compiler.zig.GenerationCache.init(std.testing.allocator);

    defer cache.deinit();

    var original = try f.analyze(std.testing.allocator, false);

    defer original.deinit();

    var changed = try f.analyze(std.testing.allocator, true);

    defer changed.deinit();

    var first = try f.compiler.zig.emitModulesCached(std.testing.allocator, &original, &cache);

    defer first.deinit();

    var second = try f.compiler.zig.emitModulesCached(std.testing.allocator, &changed, &cache);

    defer second.deinit();

    try f.sameFile(first.entry, second.entry);
    try std.testing.expectEqualStrings(first.types, second.types);
    try std.testing.expectEqualStrings(first.modules[0].name, second.modules[0].name);
    try std.testing.expect(!std.mem.eql(u8, first.modules[0].source, second.modules[0].source));
    try std.testing.expectEqual(@as(usize, 4), cache.generated);
    try std.testing.expectEqual(@as(usize, 2), cache.reused);
}

test "BT-11: dual generation fingerprints keep helper interface_digest and caller digests stable on helper body edit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    var original = try f.analyze(std.testing.allocator, false);

    defer original.deinit();

    var body_edited = try f.analyze(std.testing.allocator, true);

    defer body_edited.deinit();

    var sig_edited = try f.analyzeSignatureEdit(std.testing.allocator);

    defer sig_edited.deinit();

    const orig_helper_id = try f.helperFunctionId(original);
    const body_helper_id = try f.helperFunctionId(body_edited);
    const sig_helper_id = try f.helperFunctionId(sig_edited);
    const orig_helper = try f.compiler.zig.GenerationCache.identify(scratch, &original, .{ .function = orig_helper_id });
    const body_helper = try f.compiler.zig.GenerationCache.identify(scratch, &body_edited, .{ .function = body_helper_id });
    const sig_helper = try f.compiler.zig.GenerationCache.identify(scratch, &sig_edited, .{ .function = sig_helper_id });
    const orig_entry = try f.compiler.zig.GenerationCache.identify(scratch, &original, .entry);
    const body_entry = try f.compiler.zig.GenerationCache.identify(scratch, &body_edited, .entry);
    const sig_entry = try f.compiler.zig.GenerationCache.identify(scratch, &sig_edited, .entry);

    try std.testing.expect(!std.mem.allEqual(u8, &orig_helper.interface_digest, 0));
    try std.testing.expect(!std.mem.allEqual(u8, &orig_helper.body_digest, 0));
    try std.testing.expect(!std.mem.allEqual(u8, &orig_entry.interface_digest, 0));
    try std.testing.expect(!std.mem.allEqual(u8, &orig_entry.body_digest, 0));
    try std.testing.expectEqualSlices(u8, &orig_helper.interface_digest, &body_helper.interface_digest);
    try std.testing.expect(!std.mem.eql(u8, &orig_helper.body_digest, &body_helper.body_digest));
    try std.testing.expect(!std.mem.eql(u8, &orig_helper.digest, &body_helper.digest));
    try std.testing.expectEqualSlices(u8, &orig_entry.interface_digest, &body_entry.interface_digest);
    try std.testing.expectEqualSlices(u8, &orig_entry.body_digest, &body_entry.body_digest);
    try std.testing.expectEqualSlices(u8, &orig_entry.digest, &body_entry.digest);
    try std.testing.expect(!std.mem.eql(u8, &orig_helper.interface_digest, &sig_helper.interface_digest));
    try std.testing.expect(!std.mem.eql(u8, &orig_helper.digest, &sig_helper.digest));
    try std.testing.expect(!std.mem.eql(u8, &orig_entry.digest, &sig_entry.digest));
}

test "DX-58: cached .types reuses pruned output when unreachable helpers use vectors or growth" {
    const main =
        \\import dead from "./dead"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return live()
        \\}
        \\
        \\function live(): u64 {
        \\    return 42
        \\}
    ;
    const dead =
        \\export type Input = void
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const lanes: Vec<u8, 4> = Vec.splat(1)
        \\    const items: u8[] = []
        \\
        \\    return items.push(lanes.reduce_add).value
        \\}
    ;

    var analysis = try f.compiler.project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main },
        .{ .path = "dead.zx", .source = dead },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expectEqual(@as(usize, 2), analysis.value.ir.functions.count());

    var cache = f.compiler.zig.GenerationCache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.compiler.zig.emitModulesCached(std.testing.allocator, &analysis, &cache);

    defer first.deinit();

    var second = try f.compiler.zig.emitModulesCached(std.testing.allocator, &analysis, &cache);

    defer second.deinit();

    var uncached = try f.compiler.zig.emitModules(std.testing.allocator, &analysis);

    defer uncached.deinit();

    try std.testing.expectEqual(@as(usize, 3), cache.generated);
    try std.testing.expectEqual(@as(usize, 3), cache.reused);
    try f.same(first, second);
    try f.same(second, uncached);
    try std.testing.expect(std.mem.indexOf(u8, second.types, "pub const vec") == null);
    try std.testing.expect(std.mem.indexOf(u8, second.types, "reserveExclusive") == null);
}

test "DX-58: .types cache invalidates when helper body edit introduces new runtime needs" {
    const main =
        \\import helper from "./helper"
        \\
        \\export type Input = void
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    return helper()
        \\}
    ;
    // Keep Input = void so the helper stays a separate module unit (never inlined into main),
    // and keep both variants pure so only runtime_needs (mem.eql) changes.
    const helper_signature =
        \\export type Input = void
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output
    ;

    var sources = [_]f.compiler.project.Source{
        .{ .path = "main.zx", .source = main },
        .{ .path = "helper.zx", .source = helper_signature ++ " {\n    const a: string = \"a\"\n    const b: string = \"b\"\n\n    return a.length == b.length\n}\n" },
    };

    var original = try f.compiler.project.analyze(std.testing.allocator, &sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer original.deinit();

    sources[1].source = helper_signature ++ " {\n    const a: string = \"a\"\n    const b: string = \"b\"\n\n    return a == b\n}\n";
    var changed = try f.compiler.project.analyze(std.testing.allocator, &sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer changed.deinit();

    try std.testing.expect(original.value == .ir);
    try std.testing.expect(changed.value == .ir);

    var cache = f.compiler.zig.GenerationCache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.compiler.zig.emitModulesCached(std.testing.allocator, &original, &cache);

    defer first.deinit();

    var second = try f.compiler.zig.emitModulesCached(std.testing.allocator, &changed, &cache);

    defer second.deinit();

    try std.testing.expectEqual(@as(usize, 1), first.modules.len);
    try std.testing.expectEqual(@as(usize, 1), second.modules.len);
    try std.testing.expectEqual(@as(usize, 5), cache.generated);
    try std.testing.expectEqual(@as(usize, 1), cache.reused);
    try f.sameFile(first.entry, second.entry);
    try std.testing.expect(!std.mem.eql(u8, first.types, second.types));
    try std.testing.expect(std.mem.indexOf(u8, first.types, "eqlBytes") == null);
    try std.testing.expect(std.mem.indexOf(u8, second.types, "eqlBytes") != null);
}

test "CZ-4: .types cache regenerates a pruned record when its helper becomes reachable" {
    const main =
        \\import helper from "./helper"
        \\
        \\export type Input = void
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
    ;
    const helper =
        \\export type Input = void
        \\export type Output = { deferred_count: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    return { deferred_count: 42 }
        \\}
    ;

    var sources = [_]f.compiler.project.Source{
        .{ .path = "main.zx", .source = main ++ "\n    return 0\n}\n" },
        .{ .path = "helper.zx", .source = helper },
    };

    var original = try f.compiler.project.analyze(std.testing.allocator, &sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer original.deinit();

    sources[0].source = main ++ "\n    return helper().deferred_count\n}\n";

    var changed = try f.compiler.project.analyze(std.testing.allocator, &sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer changed.deinit();

    try std.testing.expect(original.value == .ir);
    try std.testing.expect(changed.value == .ir);
    try std.testing.expectEqual(try f.helperFunctionId(original), try f.helperFunctionId(changed));

    var cache = f.compiler.zig.GenerationCache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.compiler.zig.emitModulesCached(std.testing.allocator, &original, &cache);

    defer first.deinit();

    var second = try f.compiler.zig.emitModulesCached(std.testing.allocator, &changed, &cache);

    defer second.deinit();

    var uncached = try f.compiler.zig.emitModules(std.testing.allocator, &changed);

    defer uncached.deinit();

    try std.testing.expectEqual(@as(usize, 0), first.modules.len);
    try std.testing.expectEqual(@as(usize, 1), second.modules.len);
    try std.testing.expectEqual(@as(usize, 5), cache.generated);
    try std.testing.expect(std.mem.indexOf(u8, first.types, "deferred_count:") == null);
    try std.testing.expect(std.mem.indexOf(u8, second.types, "deferred_count:") != null);
    try f.same(second, uncached);
}

test "DX-59: .types cache regenerates when mem copy_fixed requirement transitions from push to concat" {
    const main =
        \\export type Input = u8[]
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
    ;

    var sources = [_]f.compiler.project.Source{
        .{ .path = "main.zx", .source = main ++ "\n    return in.push('!').value\n}\n" },
    };

    var cache = f.compiler.zig.GenerationCache.init(std.testing.allocator);

    defer cache.deinit();

    var original = try f.compiler.project.analyze(std.testing.allocator, &sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer original.deinit();

    try std.testing.expect(original.value == .ir);

    var first = try f.compiler.zig.emitModulesCached(std.testing.allocator, &original, &cache);

    defer first.deinit();

    sources[0].source = main ++ "\n    return in.concat(\"!\").value\n}\n";
    var changed = try f.compiler.project.analyze(std.testing.allocator, &sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer changed.deinit();

    try std.testing.expect(changed.value == .ir);

    var second = try f.compiler.zig.emitModulesCached(std.testing.allocator, &changed, &cache);

    defer second.deinit();

    var uncached = try f.compiler.zig.emitModules(std.testing.allocator, &changed);

    defer uncached.deinit();

    try std.testing.expect(std.mem.indexOf(u8, first.types, "copyBytesFixed") == null);
    try std.testing.expect(std.mem.indexOf(u8, second.types, "copyBytesFixed") != null);
    try std.testing.expect(!std.mem.eql(u8, first.types, second.types));
    try f.same(second, uncached);
}

test "DX-84: cross-program GenerationCache invalidates helper when interprocedural bounds facts eliminate IndexOutOfBounds" {
    const helper =
        \\export type Input = u8[]
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    if (in.length > 1024) {
        \\        throw error.Overflow
        \\    }
        \\
        \\    return in[0]
        \\}
    ;

    var sources_a = [_]f.compiler.project.Source{
        .{
            .path = "main.zx",
            .source =
                \\import helper from "./helper"
                \\
                \\export type Input = u8[]
                \\export type Output = u8
                \\
                \\export default function (in: Input): Output {
                \\    return helper(in)
                \\}
            ,
        },
        .{ .path = "helper.zx", .source = helper },
    };

    var sources_b = [_]f.compiler.project.Source{
        .{
            .path = "main.zx",
            .source =
                \\import helper from "./helper"
                \\
                \\export type Input = void
                \\export type Output = u8
                \\
                \\export default function (in: Input): Output {
                \\    return helper("abcd".bytes)
                \\}
            ,
        },
        .{ .path = "helper.zx", .source = helper },
    };

    var prog_a = try f.compiler.project.analyze(std.testing.allocator, &sources_a, .{ .entry = "main.zx", .root_dir = "/project" });

    defer prog_a.deinit();

    var prog_b = try f.compiler.project.analyze(std.testing.allocator, &sources_b, .{ .entry = "main.zx", .root_dir = "/project" });

    defer prog_b.deinit();

    try std.testing.expect(prog_a.value == .ir);
    try std.testing.expect(prog_b.value == .ir);

    var cache = f.compiler.zig.GenerationCache.init(std.testing.allocator);

    defer cache.deinit();

    var first = try f.compiler.zig.emitModulesCached(std.testing.allocator, &prog_a, &cache);

    defer first.deinit();

    var second = try f.compiler.zig.emitModulesCached(std.testing.allocator, &prog_b, &cache);

    defer second.deinit();

    var uncached = try f.compiler.zig.emitModules(std.testing.allocator, &prog_b);

    defer uncached.deinit();

    try std.testing.expectEqual(@as(usize, 1), first.modules.len);
    try std.testing.expectEqual(@as(usize, 1), second.modules.len);
    try std.testing.expect(std.mem.indexOf(u8, first.modules[0].source, "IndexOutOfBounds") != null);
    try std.testing.expect(std.mem.indexOf(u8, second.modules[0].source, "IndexOutOfBounds") == null);
    try f.same(second, uncached);
}
