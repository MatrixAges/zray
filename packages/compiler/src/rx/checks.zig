const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
const tree = @import("schema.zig").Tree;
const rows = @import("schema.zig").AttributeRows;
const rule = zx.facade.OperationWith(@import("generated_rx_facade"), "RxAttributeSchema", "rx_attribute_schema", .{ .wrap_out = true });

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

fn isModuleElement(comptime name: []const u8) bool {
    inline for (.{ "Call", "Task", "Loop", "Case", "Return", "Emit", "Import", "Args", "If", "Switch" }) |tag| {
        if (std.mem.eql(u8, name, tag)) return true;
    }

    return false;
}

pub fn validate(comptime name: []const u8, comptime store_field: bool, input: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const node = dsl.ast.view(input);

    if (comptime !store_field and tree.supports(@TypeOf(node)) and isModuleElement(name)) return;

    const policy = comptime std.meta.stringToEnum(Policy, name) orelse .Common;

    if (node.attributeCount() == 0 and (policy == .Common or policy == .Module)) return;

    return source(node, store_field, reporter);
}

pub fn attributeSchema(comptime Schema: type, comptime store_field: bool) type {
    return dsl.refine(Schema, struct {
        fn check(_: Schema.Data, node: anytype, _: anytype, reporter: *dsl.Reporter) dsl.Error!void {
            try validate(Schema.names[0], store_field, node, reporter);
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
    if (node.childCount() == 0) return;

    const finding = try tree.run(zx.facade.OperationWith(@import("generated_rx_facade"), "RxValidateTree", "rx_validate_tree", .{ .wrap_out = true }), allocator, node) orelse return;
    const target = tree.at(node, finding);

    if (finding.index) |index| {
        const item = target.schemaAttribute(@intCast(index));

        return reporter.fail(.{
            .code = if (finding.invalid_kind) .invalid_attribute else .context,
            .location = item.value_location,
            .element = target.name(),
            .attribute = item.name,
            .message = finding.message,
        });
    }

    if (finding.attribute) |key| return fail(target, key, finding.message, reporter);

    return reporter.fail(.{
        .code = .context,
        .location = target.location(),
        .element = target.name(),
        .message = finding.message,
    });
}

pub fn checkIf(_: std.mem.Allocator, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    if (comptime tree.supports(@TypeOf(node))) return;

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

pub fn checkSwitch(_: std.mem.Allocator, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    if (node.childCount() < 2) return;
    if (comptime tree.supports(@TypeOf(node))) return;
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

    if (comptime tree.supports(@TypeOf(parent))) {
        if (parent.childCount() == 0) return;

        const found = try tree.run(zx.facade.OperationWith(@import("generated_rx_facade"), "RxCallInputTree", "rx_call_input_tree", .{ .wrap_out = true }), allocator, parent) orelse return;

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
