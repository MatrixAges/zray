const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
pub const attribute_required = layout.attributeRequired;
pub const layout = @import("layout/root.zig");

pub const spacing = struct {
    pub const Edit = source.Edit;
    pub const Boundary = @import("source/boundaries.zig").Boundary;
    pub const collectBody = @import("source/boundaries.zig").collectBody;
    pub const format = source.formatEdits;
};

pub const indentation = layout.indentation;
pub const header = zx.syntax.header;
pub const source = @import("source.zig");
pub const length = configuration.length;
pub const rx = @import("rx/root.zig");

pub const configuration = struct {
    const generated = @import("lint_config");
    const Input = std.meta.Child(generated.Input);
    const FieldItem = std.meta.Child(std.meta.Child(@FieldType(Input, "fields")));

    pub const length = struct {
        pub const default_maximum: usize = 240;
        pub const Exceeded = struct { lines: usize, maximum: usize };

        pub fn check(text: []const u8, maximum: usize) ?Exceeded {
            const lines = checkLength(text, maximum) orelse return null;

            return .{ .lines = lines, .maximum = maximum };
        }
        pub fn count(text: []const u8) usize {
            return checkLength(text, null).?;
        }
    };
    fn checkLength(text: []const u8, maximum: ?usize) ?usize {
        var storage: [256]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&storage);

        const output = generated.executeValue(fixed.allocator(), .{
            .mode = .Length,
            .source = text,
            .maximum = if (maximum) |limit| @intCast(limit) else null,
            .fields = &.{},
        }) catch unreachable;

        return if (output.lines) |lines| @intCast(lines) else null;
    }
    fn formatYaml(allocator: std.mem.Allocator, text: []const u8, fields: anytype) std.mem.Allocator.Error![]u8 {
        return (try runYaml(allocator, text, fields, .Format)).?;
    }
    fn formatYamlEdits(allocator: std.mem.Allocator, text: []const u8, fields: anytype) std.mem.Allocator.Error!?[]u8 {
        return runYaml(allocator, text, fields, .Edits);
    }
    fn runYaml(allocator: std.mem.Allocator, text: []const u8, fields: anytype, mode: @FieldType(Input, "mode")) std.mem.Allocator.Error!?[]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        var small: [1]FieldItem = undefined;

        const items = if (fields.len <= small.len)
            small[0..fields.len]
        else
            try temporary.alloc(FieldItem, fields.len);

        for (fields, items) |field, *item| {
            item.* = .{ .start = field.span.start, .end = field.span.end, .preserve_trailing = field.preserve_trailing };
        }

        const output = generated.executeValue(temporary, .{ .mode = mode, .source = text, .maximum = null, .fields = items }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return if (output.formatted) |formatted| try allocator.dupe(u8, formatted) else null;
    }
    pub const json = struct {
        pub fn format(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
            const parsed = try std.json.parseFromSlice(std.json.Value, allocator, text, .{ .allocate = .alloc_always, .parse_numbers = false });

            defer parsed.deinit();

            const formatted = try std.json.Stringify.valueAlloc(allocator, parsed.value, .{ .whitespace = .indent_4 });

            defer allocator.free(formatted);

            return std.fmt.allocPrint(allocator, "{s}\n", .{formatted});
        }
    };
    pub const yaml = struct {
        pub const Field = struct { span: zx.Span, preserve_trailing: bool };

        pub fn format(allocator: std.mem.Allocator, text: []const u8, fields: []const Field) std.mem.Allocator.Error![]u8 {
            return formatYaml(allocator, text, fields);
        }
        pub fn formatEdits(allocator: std.mem.Allocator, text: []const u8, fields: []const Field) std.mem.Allocator.Error!?[]u8 {
            return formatYamlEdits(allocator, text, fields);
        }
    };
};

const seed = @import("lint_options").seed;
const naming = @import("naming");
pub const NameKind = if (seed) naming.NameKind else enum { value, callable, type_decl, imported_value };

const ExpressionContext = struct {
    kind: enum { zx, rx, zx_style, rx_style },
    source: ?[]const u8 = null,
    condition_item: bool = false,
};

const readability = @import("readability.zig");
const loop_postfix = @import("loop_postfix");

pub fn checkName(name: []const u8, kind: NameKind) bool {
    if (comptime seed) return naming.checkName(name, kind);

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return naming.executeValue(fixed.allocator(), .{ .name = name, .kind = switch (kind) {
        .value => .Value,
        .callable => .Callable,
        .type_decl => .TypeDecl,
        .imported_value => .ImportedValue,
    } }) catch unreachable;
}

const LoopKind = if (seed) loop_postfix.Kind else @FieldType(std.meta.Child(loop_postfix.Input), "kind");

fn checkLoopPostfix(kind: LoopKind, receiver: LoopKind, callee: LoopKind, name: []const u8) bool {
    if (comptime seed) return loop_postfix.check(kind, receiver, callee, name);

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return loop_postfix.executeIn(fixed.allocator(), &.{ .kind = kind, .receiver = receiver, .callee = callee, .name = name }) catch unreachable;
}

pub fn checkNames(program: zx.ast.Program) ?zx.Diagnostic {
    return checkViewNames(header.Native{ .program = program }, program.contracts, program.body);
}

pub fn checkViewNames(view: anytype, contracts: anytype, body: anytype) ?zx.Diagnostic {
    if (checkHeaderNames(view)) |issue| return issue;

    for (0..contracts.len) |index| {
        if (checkExpression(syntax.item(contracts, index).predicate)) |issue| return issue;
    }

    return if (body) |value| checkBlock(value, .{ .kind = .zx }) else null;
}

pub fn checkHeaderNames(view: anytype) ?zx.Diagnostic {
    if (view.functionName()) |name| {
        if (checkBinding(name, .callable)) |issue| return issue;
    }

    for (0..view.importCount()) |index| {
        const item = view.importAt(index);

        for (0..view.importNameCount(index)) |name| {
            if (checkBinding(view.importNameAt(index, name), switch (item.kind) {
                .function => .callable,
                .enumeration => .imported_value,
                .type_only => .type_decl,
            })) |issue| return issue;
        }
    }

    for (0..view.declarationCount()) |index| {
        if (checkBinding(view.declarationAt(index).name, .type_decl)) |issue| return issue;
    }

    for (0..view.constantCount()) |index| {
        if (checkBinding(view.constantAt(index).name, .value)) |issue| return issue;
    }

    return null;
}

fn checkBinding(name: zx.ast.Name, kind: NameKind) ?zx.Diagnostic {
    if (checkName(name.text, kind)) return null;

    return .{ .code = .naming, .span = name.span, .message = switch (kind) {
        .value => "value names must use snake_case",
        .callable => "function names must use camelCase",
        .type_decl => "type names must use PascalCase",
        .imported_value => "named imports must use camelCase functions, snake_case constants or PascalCase types",
    } };
}

fn checkBlock(block: anytype, context: ExpressionContext) ?zx.Diagnostic {
    for (0..block.statements.len) |statement_index| {
        const statement = syntax.item(block.statements, statement_index);

        switch (statement.value) {
            .state_update => |value| if (checkNestedExpression(value.target, false, context) orelse checkNestedExpression(value.value, false, context)) |issue| return issue,
            .evaluate => |value| if (checkNestedExpression(value, false, context)) |issue| return issue,
            .constant => |binding| {
                if (checkBinding(binding.name, .value)) |issue| return issue;
                if (checkNestedExpression(binding.value, false, context)) |issue| return issue;
            },
            .destructure => |binding| {
                if (binding.pattern) |pattern| {
                    if (checkPattern(pattern)) |issue| return issue;
                } else for (0..binding.names.len) |name_index| {
                    const name = syntax.item(binding.names, name_index);

                    if (!std.mem.eql(u8, name.text, "_")) {
                        if (checkBinding(name, .value)) |issue| return issue;
                    }
                }

                if (checkNestedExpression(binding.value, false, context)) |issue| return issue;
            },
            .branch => |branch| {
                if ((context.kind == .zx_style or context.kind == .rx_style) and readability.checkCondition(branch.condition.condition_terms, branch.condition.condition_list, true)) return .{ .code = .style, .span = branch.condition.span, .message = "if conditions with more than two terms must use a separate condition binding" };
                if (checkNestedExpression(branch.condition, false, context)) |issue| return issue;
                if (checkBlock(branch.yes, context)) |issue| return issue;

                if (branch.no) |no| {
                    if (checkBlock(no, context)) |issue| return issue;
                }
            },
            .switch_stmt => |selection| {
                if (checkNestedExpression(selection.subject, false, context)) |issue| return issue;

                for (0..selection.cases.len) |case_index| {
                    const case = syntax.item(selection.cases, case_index);

                    if (case.value) |value| {
                        if (checkNestedExpression(value, false, context)) |issue| return issue;
                    }

                    if (checkBlock(case.body, context)) |issue| return issue;
                }
            },
            .store_set => |setter| {
                if (checkNestedExpression(setter.target, false, context) orelse checkNestedExpression(setter.value, false, context)) |issue| return issue;
            },
            .result => |value| if (value) |item| {
                if (checkNestedExpression(item, false, context)) |issue| return issue;
            },
        }
    }

    return null;
}

pub fn checkViewStyle(view: anytype, contracts: anytype, body: anytype) ?zx.Diagnostic {
    return checkSourceStyle(null, view, contracts, body);
}

pub fn checkSourceStyle(text: ?[]const u8, view: anytype, contracts: anytype, body: anytype) ?zx.Diagnostic {
    if (checkHeaderNames(view)) |issue| return issue;

    for (0..contracts.len) |index| {
        if (checkReadableExpression(text, syntax.item(contracts, index).predicate)) |issue| return issue;
    }

    return if (body) |value| checkBlock(value, .{ .kind = .zx_style, .source = text }) else null;
}

pub fn checkReadableExpression(text: ?[]const u8, expression: anytype) ?zx.Diagnostic {
    return checkNestedExpression(expression, false, .{ .kind = .zx_style, .source = text });
}

pub fn checkStyleExpression(expression: anytype) ?zx.Diagnostic {
    return checkNestedExpression(expression, false, .{ .kind = .zx_style });
}

pub fn checkExpression(expression: anytype) ?zx.Diagnostic {
    return checkNestedExpression(expression, false, .{ .kind = .zx });
}

pub fn checkRxExpression(expression: anytype) ?zx.Diagnostic {
    return checkNestedExpression(expression, false, .{ .kind = .rx });
}

pub const nested_rx_conditional = "nested conditional values are not allowed in RX; use If or Switch, or move the decision to ZX and use Call.fn";

fn checkNestedExpression(expression: anytype, nested: bool, context: ExpressionContext) ?zx.Diagnostic {
    if (context.kind == .zx_style or context.kind == .rx_style) {
        if (readability.condition(context.source, expression)) {
            if (context.condition_item) return readability.item(context.source.?, expression, true);

            return checkConditionList(expression, expression.span.start, nested, context);
        }

        if (readability.checkCondition(expression.condition_terms, expression.condition_list, false)) return .{ .code = .style, .span = expression.span, .message = "boolean expressions with more than three terms must use a condition list" };

        const value = syntax.value(expression);

        const receiver: ?@TypeOf(expression) = switch (value) {
            .field => |field| field.target,
            .index => |index| index.target,
            .call => |call| call.callee,
            else => null,
        };

        if (receiver) |target| {
            const target_value = syntax.value(target);
            const callee = if (target_value == .call) syntax.value(target_value.call.callee) else target_value;

            const kind: LoopKind = switch (value) {
                .field => .Field,
                .index => .Index,
                .call => .Call,
                else => .Other,
            };

            if (checkLoopPostfix(kind, if (target_value == .call) .Call else .Other, if (callee == .identifier) .Identifier else .Other, if (callee == .identifier) callee.identifier.text else "")) {
                return .{ .code = .style, .span = .{ .start = target.span.end, .end = expression.span.end }, .message = "move loop result processing into its return callback" };
            }
        }
    }

    switch (syntax.value(expression)) {
        .state_block => |body| return checkBlock(body, context),
        .lambda => |lambda| {
            for (0..lambda.parameters.len) |name_index| {
                const name = syntax.item(lambda.parameters, name_index);

                if (checkBinding(name, .value)) |issue| return issue;
            }

            return checkNestedExpression(lambda.body, false, context);
        },
        .field => |field| return checkNestedExpression(field.target, nested, context),
        .index => |item| return checkNestedExpression(item.target, nested, context) orelse checkNestedExpression(item.index, nested, context),
        .capture, .task, .await_task, .cancel_task => |child| return checkNestedExpression(child, nested, context),
        .unary => |unary| return checkNestedExpression(unary.operand, nested, context),
        .binary => |binary| return checkNestedExpression(binary.left, nested, context) orelse checkNestedExpression(binary.right, nested, context),
        .pipeline => {
            if (context.kind == .zx_style or context.kind == .rx_style) {
                if (readability.pipeline(context.source, expression)) |issue| return issue;
            }

            var cursor = expression;

            while (syntax.value(cursor) == .pipeline) {
                const pipe = syntax.value(cursor).pipeline;

                if (checkNestedExpression(pipe.stage, nested, context)) |issue| return issue;

                cursor = pipe.input;
            }

            return checkNestedExpression(cursor, nested, context);
        },
        .conditional => |value| {
            if (context.kind == .zx_style or context.kind == .rx_style) {
                if (readability.ternary(context.source, expression)) |issue| return issue;
            }

            if (nested) return .{ .code = .style, .span = expression.span, .message = if (context.kind == .rx or context.kind == .rx_style) nested_rx_conditional else "nested conditional expressions are not allowed; use match" };

            return checkNestedExpression(value.condition, true, context) orelse checkNestedExpression(value.yes, true, context) orelse checkNestedExpression(value.no, true, context);
        },
        .match_expr => |selection| {
            if (selection.subject) |subject| {
                if (checkNestedExpression(subject, nested, context)) |issue| return issue;
            }

            for (0..selection.arms.len) |arm_index| {
                const arm = syntax.item(selection.arms, arm_index);

                if (checkNestedExpression(arm.condition, nested, context) orelse checkNestedExpression(arm.result, nested, context)) |issue| return issue;
            }

            return checkNestedExpression(selection.fallback, nested, context);
        },
        .object => |fields| for (0..fields.len) |field_index| {
            const field = syntax.item(fields, field_index);

            if (checkNestedExpression(field.value, nested, context)) |issue| return issue;
        },
        .list => |items| for (0..items.len) |item_index| {
            const item = syntax.item(items, item_index);

            if (checkNestedExpression(item, nested, context)) |issue| return issue;
        },
        .call => |call| {
            if (checkNestedExpression(call.callee, nested, context)) |issue| return issue;

            for (0..call.arguments.len) |argument_index| {
                const argument = syntax.item(call.arguments, argument_index);

                if (checkNestedExpression(argument, nested, context)) |issue| return issue;
            }
        },
        .template => |parts| for (0..parts.len) |part_index| {
            const part = syntax.item(parts, part_index);

            if (part == .expression) {
                if (checkNestedExpression(part.expression, nested, context)) |issue| return issue;
            }
        },
        else => {},
    }

    return null;
}

fn checkConditionList(expression: anytype, start: usize, nested: bool, context: ExpressionContext) ?zx.Diagnostic {
    if (expression.condition_list and expression.span.start == start) {
        switch (syntax.value(expression)) {
            .unary => |value| return checkConditionList(value.operand, start, nested, context),
            .binary => |value| {
                if (checkConditionList(value.left, start, nested, context)) |issue| return issue;

                return checkConditionItem(value.right, nested, context);
            },
            else => {},
        }
    }

    return checkConditionItem(expression, nested, context);
}

fn checkConditionItem(expression: anytype, nested: bool, context: ExpressionContext) ?zx.Diagnostic {
    if (readability.item(context.source.?, expression, false)) |issue| return issue;

    var child = context;

    child.condition_item = true;

    return checkNestedExpression(expression, nested, child);
}

fn checkPattern(pattern: anytype) ?zx.Diagnostic {
    if (syntax.bindingKind(pattern) == .name) {
        const name = syntax.bindingName(pattern);

        return if (std.mem.eql(u8, name.text, "_")) null else checkBinding(name, .value);
    }

    for (0..syntax.bindingCount(pattern)) |index| {
        if (syntax.bindingChild(pattern, index)) |child| if (checkPattern(child)) |issue| return issue;
    }

    return null;
}
