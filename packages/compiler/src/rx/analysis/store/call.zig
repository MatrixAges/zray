const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
const Indexed = frontend.ExpressionInput.Indexed;
const Store = @import("../store.zig");
const Scope = @import("references.zig").Scope;
const generated = @import("rx_options").generated_graph;

pub fn reads(allocator: std.mem.Allocator, backing: std.mem.Allocator, parsed: *const frontend.ExpressionInput.Result, scope: Scope) std.mem.Allocator.Error![]const Store.Binding {
    return switch (parsed.*) {
        .native => |result| if (generated) &.{} else collectReads(allocator, result.value.parsed.expression, scope),
        .indexed => |result| if (frontend.ExpressionInput.indexed_enabled) readsIndexed(allocator, backing, result, scope) else unreachable,
    };
}

pub fn setter(backing: std.mem.Allocator, parsed: *const frontend.ExpressionInput.Result, scope: Scope) std.mem.Allocator.Error!SetterResult {
    return switch (parsed.*) {
        .native => |result| if (generated) invalidSetterList() else selectSetter(result.value.parsed.expression, scope),
        .indexed => |result| if (frontend.ExpressionInput.indexed_enabled) setterIndexed(backing, result, scope) else unreachable,
    };
}

fn collectReads(allocator: std.mem.Allocator, expression: anytype, scope: Scope) std.mem.Allocator.Error![]const Store.Binding {
    var bindings: std.ArrayList(Store.Binding) = .empty;

    for (scope.names, 0..) |name, index| if (contains(expression, name)) {
        try bindings.append(allocator, scope.at(index));
    };

    return bindings.items;
}

fn selectSetter(expression: anytype, scope: Scope) SetterResult {
    const value = syntax.value(expression);

    if (value != .list or value.list.len != 1) return invalidSetterList();

    const path = syntax.item(value.list, 0);

    for (scope.names, 0..) |name, index| if (matches(path, name)) {
        return selectedSetter(scope.at(index));
    };

    return missingSetter(path.span.start);
}

fn selectedSetter(binding: Store.Binding) SetterResult {
    return .{ .setter = .{ .name = binding.name, .path = binding.path, .type_id = binding.type_id } };
}

fn invalidSetterList() SetterResult {
    return .{ .invalid = .{ .offset = 0, .message = "Call.setter must list exactly one complete Store Object" } };
}

fn missingSetter(offset: usize) SetterResult {
    return .{ .invalid = .{ .offset = offset, .message = "Call.setter must reference a complete Object declared by this module" } };
}

const SetterResult = union(enum) {
    setter: @import("../call/target.zig").Setter,
    invalid: struct { offset: usize, message: []const u8 },
};

fn readsIndexed(allocator: std.mem.Allocator, backing: std.mem.Allocator, parsed: Indexed, scope: Scope) std.mem.Allocator.Error![]Store.Binding {
    var arena = std.heap.ArenaAllocator.init(backing);
    var buffer: [std.heap.page_size_min / 8]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const rule = @import("generated_rx_store_reads");
    const Input = std.meta.Child(rule.Input);

    const input: Input = .{
        .source = parsed.source,
        .tree = parsed.output.expressions,
        .root = parsed.output.result,
        .scope = zx.columns.pointer(@FieldType(Input, "scope"), &scope),
    };

    const rows = try invoke(rule.executeIn, scratch.allocator(), input);
    const bindings = try allocator.alloc(Store.Binding, rows.len);

    for (rows, bindings) |row, *item| {
        item.* = .{ .name = row.name, .path = row.path, .type_id = @fromBackingInt(row.type_id) };
    }

    return bindings;
}

fn setterIndexed(backing: std.mem.Allocator, parsed: Indexed, scope: Scope) std.mem.Allocator.Error!SetterResult {
    var arena = std.heap.ArenaAllocator.init(backing);
    var buffer: [std.heap.page_size_min / 8]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const selected = try invoke(@import("generated_rx_store_setter").executeValue, scratch.allocator(), .{
        .source = parsed.source,
        .tree = parsed.output.expressions,
        .root = parsed.output.result,
        .scope = &scope,
    });

    if (selected.binding) |binding| return .{ .setter = .{
        .name = binding.name,
        .path = binding.path,
        .type_id = @fromBackingInt(binding.type_id),
    } };

    return .{ .invalid = .{ .offset = @intCast(selected.offset), .message = selected.message.? } };
}

fn invoke(comptime rule: anytype, allocator: std.mem.Allocator, input: anytype) std.mem.Allocator.Error!@typeInfo(@typeInfo(@TypeOf(rule)).@"fn".return_type.?).error_union.payload {
    return zx.columns.invoke(rule, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };
}

fn matches(expression: anytype, name: []const u8) bool {
    const node = syntax.value(expression);

    if (node == .identifier) return std.mem.eql(u8, node.identifier.text, name);
    if (node != .field) return false;

    const separator = std.mem.lastIndexOfScalar(u8, name, '.') orelse return false;
    const field = node.field;

    return std.mem.eql(u8, field.name.text, name[separator + 1 ..]) and matches(field.target, name[0..separator]);
}

fn contains(expression: anytype, name: []const u8) bool {
    if (matches(expression, name)) return true;

    return switch (syntax.value(expression)) {
        .field => |field| contains(field.target, name),
        .index => |item| contains(item.target, name) or contains(item.index, name),
        .list => |items| sequence(items, name),
        .call => |call| contains(call.callee, name) or sequence(call.arguments, name),
        .template => |parts| block: {
            for (0..parts.len) |index| {
                const part = syntax.item(parts, index);

                if (part == .expression and contains(part.expression, name)) {
                    break :block true;
                }
            }

            break :block false;
        },
        .capture, .task, .await_task, .cancel_task => |child| contains(child, name),
        .unary => |unary| contains(unary.operand, name),
        .binary => |binary| contains(binary.left, name) or contains(binary.right, name),
        .pipeline => |pipe| contains(pipe.input, name) or contains(pipe.stage, name),
        .conditional => |branch| contains(branch.condition, name) or contains(branch.yes, name) or contains(branch.no, name),
        .match_expr => |selection| block: {
            if (selection.subject) |subject| if (contains(subject, name)) {
                break :block true;
            };

            for (0..selection.arms.len) |index| {
                const arm = syntax.item(selection.arms, index);

                if (contains(arm.condition, name) or contains(arm.result, name)) {
                    break :block true;
                }
            }

            break :block contains(selection.fallback, name);
        },
        .object => |fields| block: {
            for (0..fields.len) |index| if (contains(syntax.item(fields, index).value, name)) {
                break :block true;
            };

            break :block false;
        },
        .number, .string, .boolean, .null_value, .identifier, .lambda, .state_block => false,
    };
}

fn sequence(expressions: anytype, name: []const u8) bool {
    for (0..expressions.len) |index| if (contains(syntax.item(expressions, index), name)) {
        return true;
    };

    return false;
}
