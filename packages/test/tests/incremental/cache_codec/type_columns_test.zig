const std = @import("std");
const allocation_testing = @import("allocation_testing");
const f = @import("fixture.zig");
const columns = @import("type_column_fixture");

fn row(table: f.compiler.ir.TypeTable, kind: u8) !usize {
    for (0..table.kinds.len) |index| {
        if (table.kinds[index] == kind and (kind != 1 or table.second[index] >= 2)) return index;
    }

    return error.MissingFixtureKind;
}

fn mutateTypes(allocator: std.mem.Allocator, table: *f.compiler.ir.TypeTable, mode: columns.Mode) !void {
    const object = try row(table.*, 1);
    const optional = try row(table.*, 2);
    const list = try row(table.*, 3);
    const tuple = try row(table.*, 4);
    const errors = try row(table.*, 5);
    const enumeration = try row(table.*, 7);

    try std.testing.expect(table.children.len >= 2);
    try std.testing.expect(table.field_names.len >= 2);
    try std.testing.expect(table.second[enumeration] >= 2);
    try std.testing.expect(table.second[errors] >= 1);

    switch (mode) {
        .first_length => table.first = table.first[0 .. table.first.len - 1],
        .second_length => table.second = table.second[0 .. table.second.len - 1],
        .labels_length => table.labels = table.labels[0 .. table.labels.len - 1],
        .fields_length => table.field_names = table.field_names[0 .. table.field_names.len - 1],
        .unknown_kind => {
            const kinds = try allocator.dupe(u8, table.kinds);
            kinds[0] = 9;
            table.kinds = kinds;
        },
        .scalar_identity => {
            const first = try allocator.dupe(u32, table.first);

            first[0] = 1;
            table.first = first;
        },
        .scalar_second => {
            const second = try allocator.dupe(u32, table.second);

            second[0] = 1;
            table.second = second;
        },
        .illegal_label => {
            const labels = try allocator.dupe([]const u8, table.labels);

            labels[tuple] = "Unexpected";
            table.labels = labels;
        },
        .optional_self => {
            const first = try allocator.dupe(u32, table.first);

            first[optional] = @intCast(optional);
            table.first = first;
        },
        .list_void => {
            const first = try allocator.dupe(u32, table.first);

            first[list] = 0;
            table.first = first;
        },
        .tuple_self => {
            const children = try allocator.dupe(u32, table.children);

            children[table.first[tuple]] = @intCast(tuple);
            table.children = children;
        },
        .object_self => {
            const field_types = try allocator.dupe(u32, table.field_types);

            field_types[table.first[object]] = @intCast(object);
            table.field_types = field_types;
        },
        .object_void => {
            const field_types = try allocator.dupe(u32, table.field_types);

            field_types[table.first[object]] = 0;
            table.field_types = field_types;
        },
        .object_empty_name => {
            const field_names = try allocator.dupe([]const u8, table.field_names);

            field_names[table.first[object]] = "";
            table.field_names = field_names;
        },
        .object_unsorted => {
            const field_names = try allocator.dupe([]const u8, table.field_names);
            const first = table.first[object];

            std.mem.swap([]const u8, &field_names[first], &field_names[first + 1]);

            table.field_names = field_names;
        },
        .tuple_gap => {
            const first = try allocator.dupe(u32, table.first);

            first[tuple] += 1;
            table.first = first;
        },
        .tuple_overflow => {
            const second = try allocator.dupe(u32, table.second);
            second[tuple] = std.math.maxInt(u32);
            table.second = second;
        },
        .object_gap => {
            const first = try allocator.dupe(u32, table.first);

            first[object] += 1;
            table.first = first;
        },
        .object_overflow => {
            const second = try allocator.dupe(u32, table.second);
            second[object] = std.math.maxInt(u32);
            table.second = second;
        },
        .names_gap => {
            const first = try allocator.dupe(u32, table.first);

            first[enumeration] += 1;
            table.first = first;
        },
        .names_overflow => {
            const second = try allocator.dupe(u32, table.second);
            second[enumeration] = std.math.maxInt(u32);
            table.second = second;
        },
        .enum_empty_label => {
            const labels = try allocator.dupe([]const u8, table.labels);

            labels[enumeration] = "";
            table.labels = labels;
        },
        .enum_duplicate => {
            const names = try allocator.dupe([]const u8, table.names);
            const first = table.first[enumeration];

            names[first + 1] = names[first];
            table.names = names;
        },
        .error_empty_name => {
            const names = try allocator.dupe([]const u8, table.names);

            names[table.first[errors]] = "";
            table.names = names;
        },
    }
}

fn encoded(mode: ?columns.Mode) ![]u8 {
    var analysis = try f.compiler.project.analyze(std.testing.allocator, &.{.{ .path = "columns.zx", .source = columns.source }}, .{ .entry = "columns.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);

    var artifact = try f.compiler.project.artifact.extract(std.testing.allocator, &analysis, 0);

    defer artifact.deinit();

    if (mode) |selected| try mutateTypes(artifact.arena.allocator(), &artifact.value.types, selected);

    return f.codec.encode(std.testing.allocator, artifact.value, f.context, f.identity);
}

fn rejected(allocator: std.mem.Allocator, bytes: []const u8) !void {
    const result = f.codec.decode(allocator, bytes, f.identity);

    if (result) |value| {
        var unexpected = value;

        unexpected.result.deinit();

        return error.ExpectedInvalidTypes;
    } else |err| {
        if (err == error.OutOfMemory) return err;
        try std.testing.expectEqual(error.InvalidCache, err);
    }
}

fn check(mode: columns.Mode) !void {
    const bytes = try encoded(mode);

    defer std.testing.allocator.free(bytes);

    try rejected(std.testing.allocator, bytes);
}

test "cache accepts ordinary mixed columns before mutation" {
    const bytes = try encoded(null);

    defer std.testing.allocator.free(bytes);

    var value = try f.codec.decode(std.testing.allocator, bytes, f.identity);

    defer value.result.deinit();

    try std.testing.expect(value.result.value.types.validStructure());
}

test "cache rejects first length with matching digest" {
    try check(.first_length);
}

test "cache rejects second length with matching digest" {
    try check(.second_length);
}

test "cache rejects labels length with matching digest" {
    try check(.labels_length);
}

test "cache rejects fields length with matching digest" {
    try check(.fields_length);
}

test "cache rejects unknown kind with matching digest" {
    try check(.unknown_kind);
}

test "cache rejects scalar identity with matching digest" {
    try check(.scalar_identity);
}

test "cache rejects scalar second with matching digest" {
    try check(.scalar_second);
}

test "cache rejects illegal label with matching digest" {
    try check(.illegal_label);
}

test "cache rejects optional self with matching digest" {
    try check(.optional_self);
}

test "cache rejects list void with matching digest" {
    try check(.list_void);
}

test "cache rejects tuple self with matching digest" {
    try check(.tuple_self);
}

test "cache rejects object self with matching digest" {
    try check(.object_self);
}

test "cache rejects object void with matching digest" {
    try check(.object_void);
}

test "cache rejects object empty name with matching digest" {
    try check(.object_empty_name);
}

test "cache rejects object unsorted with matching digest" {
    try check(.object_unsorted);
}

test "cache rejects tuple gap with matching digest" {
    try check(.tuple_gap);
}

test "cache rejects tuple overflow with matching digest" {
    try check(.tuple_overflow);
}

test "cache rejects object gap with matching digest" {
    try check(.object_gap);
}

test "cache rejects object overflow with matching digest" {
    try check(.object_overflow);
}

test "cache rejects names gap with matching digest" {
    try check(.names_gap);
}

test "cache rejects names overflow with matching digest" {
    try check(.names_overflow);
}

test "cache rejects enum empty label with matching digest" {
    try check(.enum_empty_label);
}

test "cache rejects enum duplicate with matching digest" {
    try check(.enum_duplicate);
}

test "cache rejects error empty name with matching digest" {
    try check(.error_empty_name);
}

test "cache releases allocations when rejecting an object self reference" {
    const bytes = try encoded(.object_self);

    defer std.testing.allocator.free(bytes);

    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, rejected, .{bytes});
}
