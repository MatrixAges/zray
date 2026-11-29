const std = @import("std");
const node = @import("../../node.zig");
const Builder = @import("../../builder.zig");
const state = @import("../state.zig");
const storage = @import("storage_seed.zig");

pub fn lower(builder: Builder, declarations: *std.ArrayList(node.Declaration), objects: []const state.Object, requirements: state.Requirements, execute: bool) std.mem.Allocator.Error!void {
    const allocator = builder.allocator;
    const writable = storage.writable(objects);
    const self = try builder.identifier("self");
    const arena_type = try builder.path(&.{ "std", "heap", "ArenaAllocator" });
    const self_pointer = try builder.expression(.{ .pointer = try builder.identifier("Self") });
    const request_parameters = try allocator.dupe(node.Field, &.{.{ .name = "self", .value = try builder.expression(.{ .pointer = try builder.identifier("Request") }) }});
    var initial: std.ArrayList(node.Field) = .empty;
    var fields: std.ArrayList(node.Field) = .empty;
    var methods: std.ArrayList(node.Declaration) = .empty;

    try emitRegion(builder, declarations, writable);
    try declarations.append(allocator, try emitReclaim(builder, objects, storage.reclaimable(objects)));

    try initial.appendSlice(allocator, &.{
        .{ .name = "parent", .value = self },
        .{ .name = "arena", .value = try builder.call(try builder.field(arena_type, "init"), &.{try builder.path(&.{ "self", "arena", "child_allocator" })}) },
    });

    try fields.appendSlice(allocator, &.{
        .{ .name = "parent", .value = self_pointer },
        .{ .name = "arena", .value = arena_type },
    });

    if (writable) try fields.append(allocator, .{ .name = "retained", .value = try builder.expression(.{ .optional_type = try builder.expression(.{ .pointer = try builder.identifier("Region") }) }), .default_value = try builder.expression(.null_value) });

    for (0..objects.len) |index| {
        const name = try std.fmt.allocPrint(allocator, "store_{d}", .{index});
        const module = try builder.identifier(try std.fmt.allocPrint(allocator, "initial_{d}", .{index}));

        try initial.append(allocator, .{ .name = name, .value = try builder.field(self, name) });
        try fields.append(allocator, .{ .name = name, .value = try builder.expression(.{ .pointer = try builder.field(module, "Output") }) });
    }

    try declarations.append(allocator, .{ .function = .{
        .name = "request",
        .parameters = try allocator.dupe(node.Field, &.{.{ .name = "self", .value = self_pointer }}),
        .return_type = try builder.identifier("Request"),
        .body = try builder.statements(&.{.{ .result = try builder.expression(.{ .object = .{ .fields = try initial.toOwnedSlice(allocator) } }) }}),
        .exported = true,
    } });

    if (execute) {
        var parameters: std.ArrayList(node.Field) = .empty;
        var arguments: std.ArrayList(node.ExpressionId) = .empty;

        try parameters.appendSlice(allocator, request_parameters);
        try parameters.append(allocator, .{ .name = "input", .value = try builder.path(&.{ "application", "Input" }) });
        try arguments.appendSlice(allocator, &.{ try builder.expression(.{ .address_of = try builder.field(self, "arena") }), try builder.identifier("input"), self });

        if (requirements.io) {
            try parameters.append(allocator, .{ .name = "io", .value = try builder.path(&.{ "std", "Io" }) });
            try arguments.append(allocator, try builder.identifier("io"));
        }

        if (requirements.process) {
            try parameters.append(allocator, .{ .name = "process", .value = try builder.path(&.{ "std", "process", "Init", "Minimal" }) });
            try arguments.append(allocator, try builder.identifier("process"));
        }

        try methods.append(allocator, .{ .function = .{
            .name = "execute",
            .parameters = try parameters.toOwnedSlice(allocator),
            .return_type = try builder.expression(.{ .error_union = .{ .inferred = true, .payload = try builder.path(&.{ "application", "Output" }) } }),
            .body = try builder.statements(&.{.{ .result = try builder.call(try builder.path(&.{ "application", "execute" }), arguments.items) }}),
            .exported = true,
        } });
    }

    const release = node.Statement{ .expression = try builder.call(try builder.path(&.{ "self", "arena", "deinit" }), &.{}) };

    const cleanup = if (writable) node.Statement{ .branch = .{
        .condition = try builder.field(self, "retained"),
        .capture = "region",
        .yes = try builder.statements(&.{.{ .assignment = .{ .target = try builder.path(&.{ "region", "arena" }), .value = try builder.field(self, "arena") } }}),
        .no = try builder.statements(&.{release}),
    } } else release;

    try methods.append(allocator, .{ .function = .{
        .name = "deinit",
        .parameters = request_parameters,
        .return_type = try builder.expression(.{ .primitive = .void }),
        .body = try builder.statements(&.{ cleanup, .{ .assignment = .{ .target = try builder.expression(.{ .dereference = self }), .value = try builder.expression(.undefined_value) } } }),
        .exported = true,
    } });

    try methods.append(allocator, try emitCommit(builder, objects));

    try declarations.append(allocator, .{ .constant = .{
        .name = "Request",
        .value = try builder.expression(.{ .container_type = .{ .fields = try fields.toOwnedSlice(allocator), .declarations = try methods.toOwnedSlice(allocator) } }),
        .exported = true,
    } });
}

fn emitCommit(builder: Builder, objects: []const state.Object) std.mem.Allocator.Error!node.Declaration {
    const allocator = builder.allocator;
    const changes = try builder.identifier("changes");
    var body: std.ArrayList(node.Statement) = .empty;

    if (storage.writable(objects)) {
        const valid = try builder.expression(.{ .try_value = try builder.call(try builder.path(&.{ "Self", "validate" }), &.{changes}) });

        try body.append(allocator, .{ .branch = .{ .condition = try builder.expression(.{ .unary = .{ .operator = .not, .operand = valid } }), .yes = try builder.statements(&.{.{ .result = null }}), .no = .{} } });

        const retained = try builder.path(&.{ "self", "retained" });
        const region = try builder.identifier("region");
        const child_allocator = try builder.path(&.{ "self", "parent", "arena", "child_allocator" });

        const fields = try allocator.dupe(node.Field, &.{
            .{ .name = "arena", .value = try builder.call(try builder.path(&.{ "std", "heap", "ArenaAllocator", "init" }), &.{child_allocator}) },
            .{ .name = "next", .value = try builder.path(&.{ "self", "parent", "retained" }) },
        });

        const create = try allocator.dupe(node.Statement, &.{
            .{ .constant = .{ .name = "region", .value = try builder.expression(.{ .try_value = try builder.call(try builder.field(child_allocator, "create"), &.{try builder.identifier("Region")}) }) } },
            .{ .assignment = .{ .target = try builder.expression(.{ .dereference = region }), .value = try builder.expression(.{ .object = .{ .fields = fields } }) } },
            .{ .assignment = .{ .target = try builder.path(&.{ "self", "parent", "retained" }), .value = region } },
            .{ .assignment = .{ .target = retained, .value = region } },
        });

        try body.append(allocator, .{ .branch = .{ .condition = try builder.expression(.{ .binary = .{ .operator = .equal, .left = retained, .right = try builder.expression(.null_value) } }), .yes = try builder.statements(create), .no = .{} } });
        try body.append(allocator, .{ .expression = try builder.call(try builder.path(&.{ "self", "parent", "apply" }), &.{changes}) });

        if (storage.reclaimable(objects)) for (objects, 0..) |object, index| {
            if (!object.writable) continue;

            const present = try builder.expression(.{ .binary = .{ .operator = .not_equal, .left = try builder.field(changes, try std.fmt.allocPrint(allocator, "store_{d}", .{index})), .right = try builder.expression(.null_value) } });
            const assign = try allocator.dupe(node.Statement, &.{.{ .assignment = .{ .target = try builder.field(try builder.path(&.{ "self", "parent" }), try std.fmt.allocPrint(allocator, "owner_{d}", .{index})), .value = retained } }});

            try body.append(allocator, .{ .branch = .{ .condition = present, .yes = try builder.statements(assign), .no = .{} } });
        };
    } else try body.append(allocator, .{ .expression = try builder.expression(.{ .try_value = try builder.call(try builder.path(&.{ "self", "parent", "commit" }), &.{changes}) }) });

    return .{ .function = .{
        .name = "commit",
        .parameters = try allocator.dupe(node.Field, &.{
            .{ .name = "self", .value = try builder.expression(.{ .pointer = try builder.identifier("Request") }) },
            .{ .name = "changes", .value = try builder.path(&.{ "application", "zx_pending" }) },
        }),
        .return_type = try builder.expression(.{ .error_union = .{ .inferred = true, .payload = try builder.expression(.{ .primitive = .void }) } }),
        .body = try builder.statements(body.items),
        .exported = true,
    } };
}

fn emitReclaim(builder: Builder, objects: []const state.Object, enabled: bool) std.mem.Allocator.Error!node.Declaration {
    const allocator = builder.allocator;
    var body: std.ArrayList(node.Statement) = .empty;
    const self = try builder.identifier("self");

    if (!enabled) {
        try body.append(allocator, .{ .discard = self });
    } else {
        try body.append(allocator, .{ .branch = .{ .condition = try builder.field(self, "release_disabled"), .yes = try builder.statements(&.{.{ .result = null }}), .no = .{} } });
        try body.append(allocator, .{ .variable = .{ .name = "link", .value = try builder.expression(.{ .address_of = try builder.field(self, "retained") }) } });

        const region = try builder.identifier("region");
        const link = try builder.identifier("link");
        var owned: ?node.ExpressionId = null;

        for (objects, 0..) |object, index| {
            if (!object.writable) continue;

            const condition = try builder.expression(.{ .binary = .{ .operator = .equal, .left = try builder.field(self, try std.fmt.allocPrint(allocator, "owner_{d}", .{index})), .right = region } });
            owned = if (owned) |previous| try builder.expression(.{ .binary = .{ .operator = .logical_or, .left = previous, .right = condition } }) else condition;
        }

        const retained = try allocator.dupe(node.Statement, &.{
            .{ .assignment = .{ .target = link, .value = try builder.expression(.{ .address_of = try builder.field(region, "next") }) } },
            .continue_loop,
        });

        const loop = try allocator.dupe(node.Statement, &.{
            .{ .branch = .{ .condition = owned.?, .yes = try builder.statements(retained), .no = .{} } },
            .{ .assignment = .{ .target = try builder.expression(.{ .dereference = link }), .value = try builder.field(region, "next") } },
            .{ .expression = try builder.call(try builder.path(&.{ "region", "arena", "deinit" }), &.{}) },
            .{ .expression = try builder.call(try builder.path(&.{ "self", "arena", "child_allocator", "destroy" }), &.{region}) },
        });

        try body.append(allocator, .{ .while_loop = .{ .condition = try builder.expression(.{ .dereference = link }), .capture = "region", .body = try builder.statements(loop) } });
    }

    return .{ .function = .{
        .name = "releaseRetired",
        .parameters = try allocator.dupe(node.Field, &.{.{ .name = "self", .value = try builder.expression(.{ .pointer = try builder.identifier("Self") }) }}),
        .return_type = try builder.expression(.{ .primitive = .void }),
        .body = try builder.statements(body.items),
        .exported = true,
    } };
}

fn emitRegion(builder: Builder, declarations: *std.ArrayList(node.Declaration), writable: bool) std.mem.Allocator.Error!void {
    const allocator = builder.allocator;
    var body: std.ArrayList(node.Statement) = .empty;

    if (writable) {
        const fields = try allocator.dupe(node.Field, &.{
            .{ .name = "arena", .value = try builder.path(&.{ "std", "heap", "ArenaAllocator" }) },
            .{ .name = "next", .value = try builder.expression(.{ .optional_type = try builder.expression(.{ .pointer = try builder.identifier("Region") }) }) },
        });

        try declarations.append(allocator, .{ .constant = .{ .name = "Region", .value = try builder.expression(.{ .struct_type = fields }) } });
        try body.append(allocator, .{ .variable = .{ .name = "region", .value = try builder.path(&.{ "self", "retained" }) } });

        try body.append(allocator, .{ .while_loop = .{ .condition = try builder.identifier("region"), .capture = "current", .body = try builder.statements(&.{
            .{ .constant = .{ .name = "next", .value = try builder.path(&.{ "current", "next" }) } },
            .{ .expression = try builder.call(try builder.path(&.{ "current", "arena", "deinit" }), &.{}) },
            .{ .expression = try builder.call(try builder.path(&.{ "self", "arena", "child_allocator", "destroy" }), &.{try builder.identifier("current")}) },
            .{ .assignment = .{ .target = try builder.identifier("region"), .value = try builder.identifier("next") } },
        }) } });

        try body.append(allocator, .{ .assignment = .{ .target = try builder.path(&.{ "self", "retained" }), .value = try builder.expression(.null_value) } });
    } else try body.append(allocator, .{ .discard = try builder.identifier("self") });

    try declarations.append(allocator, .{ .function = .{
        .name = "deinit",
        .parameters = try allocator.dupe(node.Field, &.{.{ .name = "self", .value = try builder.expression(.{ .pointer = try builder.identifier("Self") }) }}),
        .return_type = try builder.expression(.{ .primitive = .void }),
        .body = try builder.statements(body.items),
        .exported = true,
    } });
}
