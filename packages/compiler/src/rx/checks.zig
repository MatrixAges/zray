const std = @import("std");
const dsl = @import("dsl");
const tree = @import("schema.zig").Tree;
const rows = @import("schema.zig").AttributeRows;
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

pub fn validate(comptime name: []const u8, attributes: anytype, input: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const node = dsl.ast.view(input);
    const policy = comptime seedPolicy(name, @TypeOf(attributes));

    if (node.attributeCount() == 0 and (policy == .Common or policy == .Module)) return;

    if (comptime generated and rows.supports(@TypeOf(node))) {
        return source(node, policy == .StoreField, reporter);
    }

    return @import("schema/attribute/seed.zig").validate(policy, attributes, node, reporter);
}

fn seedPolicy(comptime name: []const u8, comptime Attributes: type) Policy {
    if (std.mem.eql(u8, name, "Field") and @hasField(Attributes, "value")) return .StoreField;

    return std.meta.stringToEnum(Policy, name) orelse .Common;
}

pub fn attributeSchema(comptime Schema: type) type {
    return dsl.refine(Schema, struct {
        fn check(data: Schema.Data, node: anytype, _: anytype, reporter: *dsl.Reporter) dsl.Error!void {
            try validate(Schema.names[0], data.attributes, node, reporter);
        }
    }.check);
}

fn source(node: anytype, store_field: bool, reporter: *dsl.Reporter) dsl.Error!void {
    const Input = std.meta.Child(rule.Input);
    const Borrowed = std.meta.Child(@FieldType(Input, "rows"));
    const borrowed = rows.bind(node);
    const view = borrowed.wire(Borrowed, node);
    var bytes: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&bytes);

    const result = (rule.executeIn(scratch.allocator(), &.{
        .element = node.name(),
        .rows = &view,
        .store_field = store_field,
        .has_children = node.childCount() != 0,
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

pub fn checkModule(allocator: std.mem.Allocator, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    if (node.childCount() < 2) return;

    if (comptime @import("rx_options").generated_rules and tree.supports(@TypeOf(node))) {
        return checkChildren(@import("generated_rx_module_schema"), allocator, node, reporter);
    }

    return checkModuleSeed(node, reporter);
}

fn duplicateStore(child: anytype, reporter: *dsl.Reporter) dsl.Error {
    return fail(child, if (attribute(child, "as") != null) "as" else "from", "Store reference alias is already registered", reporter);
}

fn checkModuleSeed(node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    try uniqueChildren(node, "Type", "as", reporter);

    var has_args = false;
    var has_steps = false;
    var children = node.children();
    var index: usize = 0;

    while (children.next()) |input| : (index += 1) {
        const child = dsl.ast.view(input);

        if (std.mem.eql(u8, child.name(), "Type")) {
            if (has_args or has_steps) return fail(child, "from", "Type declarations must precede Args and module steps", reporter);

            continue;
        }

        if (std.mem.eql(u8, child.name(), "Args")) {
            if (has_args or has_steps) return fail(child, "in", "Args must appear once after Type declarations and before module steps", reporter);

            has_args = true;

            continue;
        }

        has_steps = true;

        if (!std.mem.eql(u8, child.name(), "Store")) continue;

        const alias = attribute(child, "as") orelse attribute(child, "from").?;
        var earlier = node.children();

        for (0..index) |_| {
            const previous = dsl.ast.view(earlier.next().?);

            if (!std.mem.eql(u8, previous.name(), "Store")) continue;

            const prior = attribute(previous, "as") orelse attribute(previous, "from").?;

            if (std.mem.eql(u8, alias, prior)) return duplicateStore(child, reporter);
        }
    }
}

pub fn checkIf(allocator: std.mem.Allocator, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    if (comptime generated and tree.supports(@TypeOf(node))) {
        return checkChildren(@import("generated_rx_if_schema"), allocator, node, reporter);
    }

    var children = node.children();
    var index: usize = 0;

    while (children.next()) |input| : (index += 1) {
        const child = dsl.ast.view(input);

        if (!std.mem.eql(u8, child.name(), "Else")) continue;
        if (index == 0 or index + 1 != node.childCount()) return misplacedElse(child, reporter);
    }
}

fn misplacedElse(input: anytype, reporter: *dsl.Reporter) dsl.Error {
    const child = dsl.ast.view(input);

    return reporter.fail(.{
        .code = .context,
        .location = child.location(),
        .element = child.name(),
        .message = "Else must follow the If body and appear once at the end",
    });
}

pub fn checkSwitch(allocator: std.mem.Allocator, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    if (node.childCount() < 2) return;

    if (comptime generated and tree.supports(@TypeOf(node))) {
        return checkChildren(@import("generated_rx_switch_schema"), allocator, node, reporter);
    }

    try uniqueChildren(node, "Case", "value", reporter);

    var default_seen = false;
    var children = node.children();

    while (children.next()) |input| {
        const child = dsl.ast.view(input);

        if (!std.mem.eql(u8, child.name(), "Default")) continue;
        if (default_seen) return repeatedDefault(child, reporter);

        default_seen = true;
    }
}

fn repeatedDefault(input: anytype, reporter: *dsl.Reporter) dsl.Error {
    const child = dsl.ast.view(input);

    return reporter.fail(.{
        .code = .context,
        .location = child.location(),
        .element = child.name(),
        .message = "Switch allows at most one Default",
    });
}

fn checkChildren(comptime Rule: type, allocator: std.mem.Allocator, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const finding = try tree.run(Rule, allocator, node) orelse return;
    const child = dsl.ast.view(dsl.ast.childAt(node, @intCast(finding.index)));

    if (finding.key) |key| return fail(child, key, finding.message, reporter);

    return reporter.fail(.{
        .code = .context,
        .location = child.location(),
        .element = child.name(),
        .message = finding.message,
    });
}

const missing_input = "Call.fn needs in or a preceding output in the same sequence";

pub fn checkCallSequence(allocator: std.mem.Allocator, parent: anytype, context: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    if (comptime @hasDecl(@TypeOf(parent), "missingCall")) {
        if (parent.missingCall()) |location| return missingCallInput(location, reporter, missing_input);

        return;
    }

    if (comptime @TypeOf(context) == ?@import("frontend").xml_references.Sequence) {
        if (context) |sequence| {
            if (sequence.missing) |node| return missingCallInput(node.location, reporter, missing_input);

            return;
        }
    }

    if (comptime @import("rx_options").generated_rules and tree.supports(@TypeOf(parent))) {
        if (parent.childCount() == 0) return;

        const found = try tree.run(@import("generated_rx_call_input_tree"), allocator, parent) orelse return;

        return missingCallInput(tree.location(parent, found), reporter, found.message);
    }

    return checkCallTree(parent, reporter);
}

fn missingCallInput(location: dsl.ast.Location, reporter: *dsl.Reporter, message: []const u8) dsl.Error {
    return reporter.fail(.{ .code = .missing_attribute, .location = location, .element = "Call", .attribute = "in", .message = message });
}

fn checkCallTree(parent: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const sequential = !std.mem.eql(u8, parent.name(), "Parallel");
    var available = false;
    var children = parent.children();

    while (children.next()) |item| {
        const child = dsl.ast.view(item);

        const call = if (std.mem.eql(u8, child.name(), "Loop"))
            dsl.ast.view(dsl.ast.childAt(child, 0))

        else
            child;

        if (std.mem.eql(u8, call.name(), "Call")) {
            if (!available and attribute(call, "fn") != null and attribute(call, "in") == null) {
                return missingCallInput(call.location(), reporter, missing_input);
            }

            available = sequential;
        } else {
            available = sequential and std.mem.eql(u8, child.name(), "Task") and attribute(child, "out") != null;

            if (child.childCount() != 0) try checkCallTree(child, reporter);
        }
    }
}
