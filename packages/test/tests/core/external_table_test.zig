const std = @import("std");
const ir = @import("zx").ir;

fn sampleExternal(module: u32, member: []const []const u8, fallible: bool, concurrent: bool) ir.External {
    return .{
        .input = .{ .names = &.{ "Handle", null } },
        .module = @fromBackingInt(module),
        .member = member,
        .export_name = "exported_fn",
        .allocator_argument = true,
        .io_argument = false,
        .process_argument = true,
        .expand_tuple = false,
        .fallible = fallible,
        .errors = &.{"Failed"},
        .concurrent = concurrent,
    };
}

fn sampleFunction(file_name: []const u8, external: ?ir.External) ir.Function {
    return .{
        .file_name = file_name,
        .input_type = @fromBackingInt(0),
        .output_type = @fromBackingInt(0),
        .output_ownership = .copy,
        .store_mode = .transaction,
        .contracts = .{},
        .external = external,
        .symbols = .{},
        .expressions = .{},
        .body = .{},
        .stores = .{},
    };
}

test "ExternalTable stays empty for pure ZX functions and densely packs mixed functions" {
    const allocator = std.testing.allocator;
    var pure: ir.FunctionStorage = .{};

    defer pure.deinit(allocator);

    try pure.append(allocator, sampleFunction("a.zx", null));
    try pure.append(allocator, sampleFunction("b.zx", null));

    const pure_view = pure.view();

    try std.testing.expect(pure_view.validStructure());
    try std.testing.expectEqual(@as(usize, 2), pure_view.count());
    try std.testing.expectEqual(@as(usize, 0), pure_view.external.count());
    try std.testing.expectEqual(@as(?u32, null), pure_view.externals[0]);
    try std.testing.expectEqual(@as(?u32, null), pure_view.externals[1]);
    try std.testing.expectEqual(@as(?ir.External, null), pure_view.readExternal(0));

    var mixed: ir.FunctionStorage = .{};

    defer mixed.deinit(allocator);

    const ext0 = sampleExternal(0, &.{ "ns", "first" }, true, false);
    const ext1 = sampleExternal(1, &.{ "ns", "second" }, false, true);

    try mixed.append(allocator, sampleFunction("zx0.zx", null));
    try mixed.append(allocator, sampleFunction("nat0.d.zx", ext0));
    try mixed.append(allocator, sampleFunction("zx1.zx", null));
    try mixed.append(allocator, sampleFunction("nat1.d.zx", ext1));

    const view = mixed.view();

    try std.testing.expect(view.validStructure());
    try std.testing.expectEqual(@as(usize, 4), view.count());
    try std.testing.expectEqual(@as(usize, 2), view.external.count());
    try std.testing.expectEqual(@as(?u32, null), view.externals[0]);
    try std.testing.expectEqual(@as(?u32, 0), view.externals[1]);
    try std.testing.expectEqual(@as(?u32, null), view.externals[2]);
    try std.testing.expectEqual(@as(?u32, 1), view.externals[3]);

    const read0 = view.readExternal(1).?;

    try std.testing.expectEqual(ext0.module, read0.module);
    try std.testing.expectEqual(ext0.fallible, read0.fallible);
    try std.testing.expectEqual(ext0.concurrent, read0.concurrent);
    try std.testing.expectEqualStrings("first", read0.member[1]);

    const read1 = view.readExternal(3).?;

    try std.testing.expectEqual(ext1.module, read1.module);
    try std.testing.expectEqual(ext1.fallible, read1.fallible);
    try std.testing.expectEqual(ext1.concurrent, read1.concurrent);
    try std.testing.expectEqualStrings("second", read1.member[1]);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const snap = try view.snapshot(arena.allocator());

    try std.testing.expect(snap.validStructure());
    try std.testing.expectEqual(@as(usize, 2), snap.external.count());
    try std.testing.expectEqualStrings("second", snap.readExternal(3).?.member[1]);

    var bad_slot = snap;
    bad_slot.externals = &.{ null, 0, null, 2 };

    try std.testing.expect(!bad_slot.validStructure());

    var bad_cold = snap;
    bad_cold.external.fallible = &.{true};

    try std.testing.expect(!bad_cold.validStructure());
}

test "FunctionStorage pop and retainPrefix keep external side-table synchronized" {
    const allocator = std.testing.allocator;
    var storage: ir.FunctionStorage = .{};

    defer storage.deinit(allocator);

    try storage.append(allocator, sampleFunction("zx0.zx", null));
    try storage.append(allocator, sampleFunction("nat0.d.zx", sampleExternal(0, &.{"a"}, true, false)));
    try storage.append(allocator, sampleFunction("zx1.zx", null));
    try storage.append(allocator, sampleFunction("nat1.d.zx", sampleExternal(1, &.{"b"}, false, true)));

    const popped_native = storage.pop(allocator).?;

    try std.testing.expect(popped_native.external != null);
    try std.testing.expectEqual(@as(usize, 3), storage.count());
    try std.testing.expectEqual(@as(usize, 1), storage.external.count());
    try std.testing.expect(storage.view().validStructure());

    const popped_zx = storage.pop(allocator).?;

    try std.testing.expect(popped_zx.external == null);
    try std.testing.expectEqual(@as(usize, 2), storage.count());
    try std.testing.expectEqual(@as(usize, 1), storage.external.count());
    try storage.append(allocator, sampleFunction("nat2.d.zx", sampleExternal(2, &.{"c"}, true, true)));
    try std.testing.expectEqual(@as(usize, 2), storage.external.count());

    storage.retainPrefix(2);

    try std.testing.expectEqual(@as(usize, 2), storage.count());
    try std.testing.expectEqual(@as(usize, 1), storage.external.count());
    try std.testing.expect(storage.view().validStructure());

    storage.retainPrefix(1);

    try std.testing.expectEqual(@as(usize, 1), storage.count());
    try std.testing.expectEqual(@as(usize, 0), storage.external.count());
    try std.testing.expect(storage.view().validStructure());
}

test "SignatureStorage densely packs cold external rows and validates structure" {
    const allocator = std.testing.allocator;
    var sigs: ir.SignatureTable.Storage = .{};

    defer sigs.deinit(allocator);

    try sigs.append(allocator, .{
        .file_name = "zx.zx",
        .input_type = @fromBackingInt(0),
        .output_type = @fromBackingInt(0),
        .output_ownership = .copy,
        .external = null,
    });

    try sigs.append(allocator, .{
        .file_name = "nat.d.zx",
        .input_type = @fromBackingInt(0),
        .output_type = @fromBackingInt(0),
        .output_ownership = .borrowed,
        .external = sampleExternal(3, &.{"op"}, true, false),
    });

    const view = sigs.view();

    try std.testing.expect(view.validStructure());
    try std.testing.expectEqual(@as(usize, 2), view.count());
    try std.testing.expectEqual(@as(usize, 1), view.external.count());
    try std.testing.expectEqual(@as(?ir.External, null), view.readExternal(0));
    try std.testing.expectEqual(@as(ir.NativeModuleId, @fromBackingInt(3)), view.readExternal(1).?.module);
}
