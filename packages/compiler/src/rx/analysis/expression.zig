const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");

pub const Diagnostic = struct { issue: zx.Diagnostic, location: rx.ast.Location };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: union(enum) { ir: zx.ir.Program, diagnostic: Diagnostic },
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn checkValues(allocator: std.mem.Allocator, input: anytype, owner: []const u8) std.mem.Allocator.Error!?Diagnostic {
    const node = rx.ast.view(input);

    for (0..node.attributeCount()) |index| {
        const attribute = node.schemaAttribute(index);

        if (attribute.kind != .expression) continue;
        if (rx.isTypeAttribute(node.name(), attribute.name)) continue;

        var parsed = try Attribute.parse(allocator, attribute, owner);

        defer parsed.deinit();

        if (parsed.diagnostic()) |issue| return diagnostic(attribute, try issue.clone(allocator));
        if (try Attribute.checkStyle(allocator, &parsed)) |issue| return diagnostic(attribute, try issue.clone(allocator));
    }

    var children = node.children();

    while (children.next()) |child| {
        if (try checkValues(allocator, child, owner)) |issue| return issue;
    }

    return null;
}

pub fn compile(allocator: std.mem.Allocator, path: []const u8, attribute: rx.ast.Attribute, options: frontend.expressions.Options) std.mem.Allocator.Error!Result {
    var parsed = try Attribute.parse(allocator, attribute, path);

    defer parsed.deinit();

    return compileParsed(allocator, &parsed, attribute, options, false);
}

pub fn compileParsed(allocator: std.mem.Allocator, parsed: *const frontend.ExpressionInput.Result, attribute: rx.ast.Attribute, options: frontend.expressions.Options, comptime linking: bool) std.mem.Allocator.Error!Result {
    if (parsed.diagnostic()) |issue| {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        var owned = issue;
        owned.message = try arena.allocator().dupe(u8, issue.message);
        owned.message_allocator = null;

        return .{ .arena = arena, .value = .{ .diagnostic = diagnostic(attribute, owned) } };
    }

    var analyzed = try frontend.expressions.compileInput(allocator, parsed, options, linking);

    errdefer analyzed.deinit();

    if (analyzed.value == .diagnostic) return .{ .arena = analyzed.arena, .value = .{ .diagnostic = diagnostic(attribute, analyzed.value.diagnostic) } };

    var program = analyzed.value.ir;

    // The expression analyzer publishes its own span columns, even when borrowing types.
    try relocate(analyzed.arena.allocator(), attribute, &program.expressions.span_start, &program.expressions.span_end);
    try relocate(analyzed.arena.allocator(), attribute, &program.symbols.span_start, &program.symbols.span_end);

    return .{ .arena = analyzed.arena, .value = .{ .ir = program } };
}

fn relocate(arena: std.mem.Allocator, attribute: rx.ast.Attribute, starts: *[]const u64, ends: *[]const u64) std.mem.Allocator.Error!void {
    const next_starts = try arena.alloc(u64, starts.*.len);
    const next_ends = try arena.alloc(u64, ends.*.len);

    for (starts.*, ends.*, next_starts, next_ends) |start, end, *target_start, *target_end| {
        const span = sourceSpan(attribute, .{ .start = @intCast(start), .end = @intCast(end) });

        target_start.* = span.start;
        target_end.* = span.end;
    }

    starts.* = next_starts;
    ends.* = next_ends;
}

fn diagnostic(attribute: rx.ast.Attribute, issue: zx.Diagnostic) Diagnostic {
    var mapped = issue;

    mapped.span = sourceSpan(attribute, issue.span);

    return .{ .issue = mapped, .location = rx.attributeLocation(attribute, issue.span.start) orelse attribute.value_location };
}

fn sourceSpan(attribute: rx.ast.Attribute, span: zx.Span) zx.Span {
    const start = rx.attributeByteOffset(attribute, span.start, false) orelse attribute.value_location.offset;

    return .{
        .start = start,
        .end = if (span.start == span.end) start else rx.attributeByteOffset(attribute, span.end, true) orelse attribute.value_location.offset,
    };
}

pub const Scope = struct {
    const Bindings = frontend.expressions.BindingColumns;
    const ParseResult = frontend.ExpressionInput.Result;

    pub const Selection = struct {
        bindings: Bindings,
        positions: ?[]const u32 = null,
    };
    pub fn select(allocator: std.mem.Allocator, parsed: *const ParseResult, bindings: Bindings, facts: []const []const u8) std.mem.Allocator.Error!Selection {
        const names = bindings.names;

        if (names.len < 2 or parsed.diagnostic() != null) return .{ .bindings = bindings };

        const positions = switch (parsed.*) {
            .native => |result| try native(allocator, result.value.parsed.expression, names, facts),
            .indexed => |result| if (frontend.ExpressionInput.indexed_enabled) return indexed(allocator, result, bindings, facts) else unreachable,
        };

        if (positions.len == names.len) return .{ .bindings = bindings };

        const selected_names = try allocator.alloc([]const u8, positions.len);
        const selected_types = try allocator.alloc(zx.ir.TypeId, positions.len);

        for (positions, selected_names, selected_types) |index, *name, *type_id| {
            name.* = names[index];
            type_id.* = bindings.types[index];
        }

        return .{ .bindings = .{ .names = selected_names, .types = selected_types }, .positions = positions };
    }
    fn indexed(allocator: std.mem.Allocator, input: frontend.ExpressionInput.Indexed, bindings: Bindings, facts: []const []const u8) std.mem.Allocator.Error!Selection {
        const rule = @import("generated_rx_expression_scope");

        const request: std.meta.Child(rule.Input) = .{
            .source = input.source,
            .nodes = input.output.expressions.nodes,
            .names = bindings.names,
            .types = @ptrCast(bindings.types),
            .facts = facts,
        };

        const selected = zx.columns.invoke(rule.executeValue, allocator, &request) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        return .{ .bindings = .{ .names = selected.names, .types = @ptrCast(selected.types) }, .positions = selected.positions };
    }
    fn native(allocator: std.mem.Allocator, expression: *const zx.ast.Expression, names: []const []const u8, facts: []const []const u8) std.mem.Allocator.Error![]const u32 {
        var selected: std.ArrayList(u32) = .empty;

        for (names, 0..) |name, index| {
            if (@import("expression_scope/seed.zig").includes(expression, facts, name)) try selected.append(allocator, @intCast(index));
        }

        return selected.items;
    }
};

pub const Attribute = struct {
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

        if (comptime frontend.ExpressionInput.indexed_enabled) {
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

                break :block try ValuePolicy.indexed(scratch.allocator(), &view, result.output.result);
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
};
