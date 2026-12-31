const std = @import("std");
const bundle_config = @import("bundle_config");
const compiler = @import("compiler");
const allocator = std.testing.allocator;
const io = std.testing.io;

const bundle_path = if (std.fs.path.isAbsolute(bundle_config.std_bundle_path))
    bundle_config.std_bundle_path

else
    std.fmt.comptimePrint("{s}/{s}", .{ bundle_config.root, bundle_config.std_bundle_path });

test "precompiled std.zxcir exports exactly the bundled standard modules without internal leaks" {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, bundle_path, allocator, .limited(64 * 1024 * 1024));

    defer allocator.free(bytes);

    try std.testing.expect(std.mem.startsWith(u8, bytes, "ZXSB"));

    var toc = try compiler.library.codec.inspectBinary(allocator, bytes);

    defer toc.deinit();

    try std.testing.expectEqual(@as(usize, 26), toc.names.len);

    var decoded = try compiler.library.codec.decodeIndexed(allocator, bytes);

    defer decoded.library.deinit();

    const metas = compiler.project.standard_sources.module_metas;

    for (toc.names) |name| {
        const bundled = for (metas) |m| { if (m.bundle and std.mem.eql(u8, m.specifier, name)) break true; } else false;

        try std.testing.expect(bundled);
    }

    var bundled_count: usize = 0;

    for (metas) |meta| {
        const found = decoded.names.find(decoded.library.exports, meta.specifier);

        if (meta.bundle) {
            bundled_count += 1;

            try std.testing.expect(found != null);
        } else {
            try std.testing.expect(found == null);
        }
    }

    try std.testing.expectEqual(@as(usize, 26), bundled_count);
    try std.testing.expectEqual(@as(usize, 26), decoded.library.exports.len);

    const enc_idx = decoded.names.find(decoded.library.exports, "std:encoding") orelse return error.MissingStdEncoding;

    for (decoded.library.exports[enc_idx].members) |member| {
        try std.testing.expect(!std.mem.eql(u8, member.name, "trustValidatedUtf8Slice"));
    }

    const fn_count = decoded.library.program.functions.count();

    try std.testing.expect(fn_count > 0);
    try std.testing.expect(fn_count < 5000);
}

test "std.zxcir decodeBinarySlice extracts minimal validated subgraphs for std:bytes and std:json" {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, bundle_path, allocator, .limited(64 * 1024 * 1024));

    defer allocator.free(bytes);

    var bytes_sliced = try compiler.library.codec.decodeBinarySlice(allocator, bytes, &.{"std:bytes"});

    defer bytes_sliced.library.deinit();

    try std.testing.expectEqual(@as(usize, 1), bytes_sliced.library.exports.len);
    try std.testing.expectEqualStrings("std:bytes", bytes_sliced.library.exports[0].name);
    try std.testing.expect(bytes_sliced.library.program.functions.count() > 0 and bytes_sliced.library.program.functions.count() < 200);
    try std.testing.expect(bytes_sliced.library.program.types.kinds.len < 300);
    try compiler.project.compiled.validate(allocator, bytes_sliced.library.graph());

    var json_sliced = try compiler.library.codec.decodeBinarySlice(allocator, bytes, &.{"std:json"});

    defer json_sliced.library.deinit();

    try std.testing.expectEqual(@as(usize, 1), json_sliced.library.exports.len);
    try std.testing.expectEqualStrings("std:json", json_sliced.library.exports[0].name);
    try std.testing.expect(json_sliced.library.program.functions.count() > bytes_sliced.library.program.functions.count());
    try compiler.project.compiled.validate(allocator, json_sliced.library.graph());
}
