const std = @import("std");
const compiler = @import("compiler");

const fixtures = [_]compiler.project.Source{
    .{ .path = "main.zx", .source = @embedFile("fixtures/main.zx") },
    .{ .path = "types.zx", .source = @embedFile("fixtures/types.zx") },
    .{ .path = "bump_id.zx", .source = @embedFile("fixtures/bump_id.zx") },
    .{ .path = "bump_tuple.zx", .source = @embedFile("fixtures/bump_tuple.zx") },
    .{ .path = "flip_kind.zx", .source = @embedFile("fixtures/flip_kind.zx") },
    .{ .path = "kind_score.zx", .source = @embedFile("fixtures/kind_score.zx") },
    .{ .path = "advance_entry.zx", .source = @embedFile("fixtures/advance_entry.zx") },
    .{ .path = "maybe_bump.zx", .source = @embedFile("fixtures/maybe_bump.zx") },
    .{ .path = "map_ids.zx", .source = @embedFile("fixtures/map_ids.zx") },
    .{ .path = "sum_ids.zx", .source = @embedFile("fixtures/sum_ids.zx") },
};

fn findKindEnumName(source: []const u8) ![]const u8 {
    var cursor: usize = 0;

    while (std.mem.indexOfPos(u8, source, cursor, "const zx_type_")) |pos| {
        const name_start = pos + "const ".len;
        const eq = std.mem.indexOfPos(u8, source, name_start, " = ") orelse break;
        const rhs_start = eq + " = ".len;
        const semi = std.mem.indexOfScalarPos(u8, source, rhs_start, ';') orelse break;
        const rhs = source[rhs_start..semi];

        if (std.mem.startsWith(u8, rhs, "enum") and std.mem.indexOf(u8, rhs, "Literal") != null and std.mem.indexOf(u8, rhs, "Add") != null) {
            return source[name_start..eq];
        }

        cursor = semi + 1;
    }

    return error.MissingKindEnum;
}

fn verifyGeneratedTypes(source: []const u8) !void {
    const kind_enum = try findKindEnumName(source);
    var u32_aliases: usize = 0;
    var enum_aliases: usize = 0;
    var entry_structs: usize = 0;
    var cursor: usize = 0;

    while (std.mem.indexOfPos(u8, source, cursor, "const value_")) |pos| {
        const name_start = pos + "const ".len;
        const eq = std.mem.indexOfPos(u8, source, name_start, " = ") orelse break;
        const rhs_start = eq + " = ".len;
        const semi = std.mem.indexOfScalarPos(u8, source, rhs_start, ';') orelse break;
        const rhs = std.mem.trim(u8, source[rhs_start..semi], " \t\r\n");

        if (std.mem.eql(u8, rhs, "u32")) {
            u32_aliases += 1;
        } else if (std.mem.eql(u8, rhs, kind_enum)) {
            enum_aliases += 1;
        } else if (std.mem.startsWith(u8, rhs, "struct")) {
            try std.testing.expect(std.mem.indexOf(u8, rhs, "id: u32") == null);
            try std.testing.expect(std.mem.indexOf(u8, rhs, "kind: ") == null);
            try std.testing.expect(std.mem.indexOf(u8, rhs, "@\"0\": u32") == null);

            if (std.mem.indexOf(u8, rhs, "node: ") != null and std.mem.indexOf(u8, rhs, "count: u32") != null) {
                entry_structs += 1;
            }
        }

        cursor = semi + 1;
    }

    try std.testing.expect(u32_aliases >= 2);
    try std.testing.expect(enum_aliases >= 1);
    try std.testing.expect(entry_structs >= 1);
}

test "unboxed single-scalar wrappers emit direct value_* type aliases in bundle and standalone output" {
    var analysis = try compiler.project.analyze(std.testing.allocator, &fixtures, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    if (analysis.value == .diagnostic) std.debug.print("unexpected diagnostic: {s}\n", .{analysis.value.diagnostic.message});

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    try verifyGeneratedTypes(bundle.types);

    const standalone = try compiler.zig.emit(std.testing.allocator, analysis.value.ir);

    defer std.testing.allocator.free(standalone);

    try verifyGeneratedTypes(standalone);
}

test "unboxed single-scalar wrappers preserve direct value_* aliases across library roundtrip" {
    var analysis = try compiler.project.analyze(std.testing.allocator, &fixtures, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);

    var library = try compiler.library.link(std.testing.allocator, &.{.{ .name = "run", .analysis = &analysis }});

    defer library.deinit();

    const bytes = try compiler.library.codec.encode(std.testing.allocator, &library);

    defer std.testing.allocator.free(bytes);

    var decoded = try compiler.library.codec.decode(std.testing.allocator, bytes);

    defer decoded.deinit();

    const program = try decoded.module(0);

    try std.testing.expect(try compiler.validateIr(std.testing.allocator, program) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, program);

    defer bundle.deinit(std.testing.allocator);

    try verifyGeneratedTypes(bundle.types);
}
