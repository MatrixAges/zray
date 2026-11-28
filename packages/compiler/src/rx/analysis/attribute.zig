const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const frontend = @import("frontend");
const lint = @import("lint");

pub fn parse(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8) std.mem.Allocator.Error!frontend.ExpressionInput.Result {
    return parseWithOwnership(allocator, attribute, owner, false);
}

pub fn parseBorrowed(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8) std.mem.Allocator.Error!frontend.ExpressionInput.Result {
    return parseWithOwnership(allocator, attribute, owner, true);
}

fn parseWithOwnership(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8, comptime borrowed: bool) std.mem.Allocator.Error!frontend.ExpressionInput.Result {
    var result: frontend.ExpressionInput.Result = switch (attribute.kind) {
        .string => .{ .native = try frontend.stringExpression(allocator, attribute.value, owner) },
        .expression => if (borrowed)
            try frontend.parseBorrowedExpressionInput(allocator, attribute.value, owner)
        else
            try frontend.parseExpressionInput(allocator, attribute.value, owner),
    };

    errdefer result.deinit();

    if (result.diagnostic() != null) return result;

    if (comptime frontend.ExpressionInput.indexed_enabled and @import("rx_options").generated_graph) {
        if (result == .indexed) try result.indexed.prepareOrder();
    }

    if (try validate(allocator, &result)) |issue| {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        var owned = issue;
        owned.message = try arena.allocator().dupe(u8, issue.message);
        owned.message_allocator = null;

        result.deinit();

        return .{ .native = .{ .arena = arena, .value = .{ .diagnostic = owned } } };
    }

    return result;
}

pub fn checkStyle(allocator: std.mem.Allocator, input: *const frontend.ExpressionInput.Result) std.mem.Allocator.Error!?zx.Diagnostic {
    return switch (input.*) {
        .native => |result| lint.checkReadableExpression(result.value.parsed.source, result.value.parsed.expression),
        .indexed => |result| if (frontend.ExpressionInput.indexed_enabled) block: {
            var scratch = std.heap.ArenaAllocator.init(allocator);

            defer scratch.deinit();

            const view = try result.view(scratch.allocator());

            break :block lint.checkReadableExpression(result.source, view.expression(result.output.result));
        } else unreachable,
    };
}

fn validate(allocator: std.mem.Allocator, input: *const frontend.ExpressionInput.Result) std.mem.Allocator.Error!?zx.Diagnostic {
    return switch (input.*) {
        .native => |result| check(result.value.parsed.expression),
        .indexed => |result| if (frontend.ExpressionInput.indexed_enabled) block: {
            var scratch = std.heap.ArenaAllocator.init(allocator);

            defer scratch.deinit();

            const view = try result.view(scratch.allocator());

            if (comptime @import("rx_options").generated_graph) {
                break :block try ValuePolicy.indexed(scratch.allocator(), &view, result.output.result);
            }

            break :block check(view.expression(result.output.result));
        } else unreachable,
    };
}

fn check(expression: anytype) ?zx.Diagnostic {
    return ValuePolicy.validateValue(expression) orelse lint.checkRxExpression(expression);
}

pub const ValuePolicy = struct {
    const syntax = zx.syntax.borrow;
    const object_selection = frontend.object_selection;
    pub const message = "RX values cannot contain calls or callbacks; move logic to ZX and use Call.fn or Call.module";
    pub fn indexed(allocator: std.mem.Allocator, view: *const frontend.ExpressionInput.View, root: u64) std.mem.Allocator.Error!?zx.Diagnostic {
        const rule = @import("generated_rx_value_policy");
        const Input = std.meta.Child(rule.Input);
        const tree = view.storage.expressions;
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [64 * @sizeOf(u64)]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        const input: Input = .{
            .source = view.source,
            .tree = zx.columns.pointer(@FieldType(Input, "tree"), tree),
            .order = &.{ .offsets = view.order.expressions, .edges = view.order.edges },
            .root = root,
        };

        const result = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        const detail: struct { @FieldType(zx.Diagnostic, "code"), []const u8 } = switch (result.issue) {
            .None => return null,
            .Unsupported => .{ .unsupported, message },
            .SelectionArity => .{ .type_mismatch, object_selection.arity_message },
            .SelectionArray => .{ .type_mismatch, object_selection.array_message },
            .SelectionLiteral => .{ .type_mismatch, object_selection.literal_message },
            .NestedConditional => .{ .style, @import("lint").nested_rx_conditional },
        };

        return .{ .code = detail[0], .message = detail[1], .span = zx.syntax.header.span(tree.nodes[@intCast(result.node)].span) };
    }

    pub fn validateValue(expression: anytype) ?zx.Diagnostic {
        switch (syntax.value(expression)) {
            .call => {
                if (!object_selection.matches(expression)) return .{ .code = .unsupported, .span = expression.span, .message = message };

                return object_selection.validate(expression) orelse validateValue(syntax.value(syntax.value(expression).call.callee).field.target);
            },
            .pipeline, .lambda, .state_block, .capture, .task, .await_task, .cancel_task => return .{ .code = .unsupported, .span = expression.span, .message = message },
            .field => |field| return validateValue(field.target),
            .index => |item| return validateValue(item.target) orelse validateValue(item.index),
            .unary => |unary| return validateValue(unary.operand),
            .binary => |binary| return validateValue(binary.left) orelse validateValue(binary.right),
            .conditional => |branch| return validateValue(branch.condition) orelse validateValue(branch.yes) orelse validateValue(branch.no),
            .object => |fields| for (0..fields.len) |index| {
                const field = syntax.item(fields, index);

                if (validateValue(field.value)) |issue| return issue;
            },
            .list => |items| for (0..items.len) |index| {
                const item = syntax.item(items, index);

                if (validateValue(item)) |issue| return issue;
            },
            .template => |parts| for (0..parts.len) |index| {
                const part = syntax.item(parts, index);

                if (part == .expression) if (validateValue(part.expression)) |issue| return issue;
            },
            .match_expr => |selection| {
                if (selection.subject) |subject| if (validateValue(subject)) |issue| return issue;

                for (0..selection.arms.len) |index| {
                    const arm = syntax.item(selection.arms, index);

                    if (validateValue(arm.condition) orelse validateValue(arm.result)) |issue| return issue;
                }

                return validateValue(selection.fallback);
            },
            .identifier, .number, .boolean, .string, .null_value => {},
        }

        return null;
    }
};
