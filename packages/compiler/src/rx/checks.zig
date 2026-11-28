const std = @import("std");
const dsl = @import("dsl");
const rows = @import("schema/attribute/rows.zig");
const generated = @import("rx_options").generated_rules;
const rule = if (generated) @import("generated_rx_attribute_schema") else void;
pub const Policy = enum { Common, Module, Call, Import, Type, Field, StoreField, Route };

pub fn fail(input: anytype, key: []const u8, message: []const u8, reporter: *dsl.Reporter) dsl.Error {
    const node = dsl.ast.view(input);

    for (0..node.attributeCount()) |index| {
        const item = node.schemaAttribute(index);

        if (std.mem.eql(u8, item.name, key)) return reporter.fail(.{
            .code = .context,
            .location = item.value_location,
            .element = node.name(),
            .attribute = key,
            .message = message,
        });
    }

    return reporter.fail(.{
        .code = .context,
        .location = node.location(),
        .element = node.name(),
        .attribute = key,
        .message = message,
    });
}

pub fn attribute(input: anytype, name: []const u8) ?[]const u8 {
    return if (find(input, name)) |item| item.value else null;
}

pub fn uniqueChildren(input: anytype, tag: []const u8, key: []const u8, reporter: *dsl.Reporter) dsl.Error!void {
    const node = dsl.ast.view(input);
    var children = node.children();
    var index: usize = 0;

    while (children.next()) |item| : (index += 1) {
        const child = dsl.ast.view(item);

        if (!std.mem.eql(u8, child.name(), tag)) continue;

        const current = find(child, key).?;
        var earlier = node.children();

        for (0..index) |_| {
            const previous = dsl.ast.view(earlier.next().?);

            if (!std.mem.eql(u8, previous.name(), tag)) continue;

            const prior = find(previous, key).?;

            if (current.kind == prior.kind and std.mem.eql(u8, current.value, prior.value)) {
                return fail(child, key, "Duplicate RX declaration", reporter);
            }
        }
    }
}

fn find(input: anytype, name: []const u8) ?dsl.ast.Attribute {
    const node = dsl.ast.view(input);

    for (0..node.attributeCount()) |index| {
        const item = node.schemaAttribute(index);

        if (std.mem.eql(u8, item.name, name)) return item;
    }

    return null;
}

pub fn validate(comptime policy: Policy, attributes: anytype, input: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const node = dsl.ast.view(input);
    const count = node.attributeCount();

    if (count == 0 and (policy == .Common or policy == .Module)) return;
    if (comptime generated and rows.supports(@TypeOf(node))) return source(policy, attributes, node, reporter);

    return @import("schema/attribute/seed.zig").validate(policy, attributes, node, reporter);
}

pub fn attributeSchema(comptime Schema: type, comptime policy: Policy) type {
    return dsl.refine(Schema, struct {
        fn check(data: Schema.Data, node: anytype, _: anytype, reporter: *dsl.Reporter) dsl.Error!void {
            try validate(policy, data.attributes, node, reporter);
        }
    }.check);
}

fn source(comptime policy: Policy, attributes: anytype, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const Input = std.meta.Child(rule.Input);
    const Reference = std.meta.Child(@FieldType(Input, "reference"));
    const Attributes = std.meta.Child(@FieldType(Input, "attributes"));
    const Borrowed = std.meta.Child(@FieldType(Attributes, "rows"));
    const borrowed = rows.bind(node);
    const view = borrowed.wire(Borrowed, node);
    var bytes: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&bytes);

    const result = (rule.executeValue(scratch.allocator(), &.{
        .attributes = &.{
            .element = node.name(),
            .rows = &view,
            .store_field = policy == .StoreField,
        },
        .reference = &.{
            .policy = if (policy == .StoreField) .Common else @field(@FieldType(Reference, "policy"), @tagName(policy)),
            .reference = switch (policy) {
                .Module => attributes.@"fn",
                .Call => attributes.module,
                .Import, .Type => attributes.from,
                .Route => attributes.service,
                else => null,
            },
            .identifier = switch (policy) {
                .Type => attributes.as,
                .Field => attributes.name,
                else => "",
            },
            .has_children = policy == .Module and node.childCount() != 0,
            .has_function = policy == .Call and attributes.@"fn" != null,
            .has_setter = policy == .Call and attributes.setter != null,
        },
    }) catch unreachable) orelse return;

    if (result.index) |index| {
        const item = node.schemaAttribute(@intCast(index));

        return reporter.fail(.{
            .code = if (result.invalid_kind) .invalid_attribute else .context,
            .location = item.value_location,
            .element = node.name(),
            .attribute = item.name,
            .message = result.message,
        });
    }

    return fail(node, result.attribute.?, result.message, reporter);
}
