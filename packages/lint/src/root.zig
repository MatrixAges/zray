const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
pub const attribute_required = layout.attributeRequired;

pub const spacing = struct {
    pub const Edit = source.Edit;
    pub const Boundary = source.Boundary;
    pub const collectBody = source.collectBody;
    pub const format = source.formatEdits;
};

pub const indentation = layout.indentation;
pub const header = zx.syntax.header;
pub const source = @import("source.zig");
pub const length = configuration.length;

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

const readability = source.readability;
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

pub const layout = struct {
    const generated = @import("lint_layout");
    pub const use_default_width = 0;

    pub fn format(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, width: usize, level: usize) std.mem.Allocator.Error![]u8 {
        return apply(allocator, text, projection, .{ .width = width, .level = level }, null);
    }
    pub fn formatWithLineEnding(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, width: usize, level: usize, newline: []const u8) std.mem.Allocator.Error![]u8 {
        return apply(allocator, text, projection, .{ .width = width, .level = level }, newline);
    }
    pub fn indent(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, level: usize) std.mem.Allocator.Error![]u8 {
        return apply(allocator, text, projection, .{ .level = level, .indent_only = true }, null);
    }
    pub fn formatAttribute(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, level: usize, prefix: usize, newline: []const u8) std.mem.Allocator.Error![]u8 {
        return apply(allocator, text, projection, .{ .level = level, .prefix = prefix, .suffix = 1 }, newline);
    }
    fn apply(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, options: Options, newline: ?[]const u8) std.mem.Allocator.Error![]u8 {
        if (projection.failed) return error.OutOfMemory;

        return formatProjected(allocator, text, projection, options, newline);
    }
    pub const Projection = struct {
        allocator: std.mem.Allocator,
        raw_tokens: []const RawSpan,
        raw_comments: []const RawSpan,
        ops: std.ArrayList(Op) = .empty,
        failed: bool = false,
        pub fn init(allocator: std.mem.Allocator, _: []const u8, tokens: anytype, comments: anytype) std.mem.Allocator.Error!Projection {
            const raw_tokens = try allocator.alloc(RawSpan, tokens.len);

            errdefer allocator.free(raw_tokens);

            const raw_comments = try allocator.alloc(RawSpan, comments.len);

            for (0..tokens.len, raw_tokens) |index, *target| {
                const span = zx.syntax.header.span(syntax.item(tokens, index).span);

                target.* = .{ .start = @intCast(span.start), .end = @intCast(span.end) };
            }

            for (0..comments.len, raw_comments) |index, *target| {
                const span = zx.syntax.header.span(syntax.item(comments, index));

                target.* = .{ .start = @intCast(span.start), .end = @intCast(span.end) };
            }

            return .{ .allocator = allocator, .raw_tokens = raw_tokens, .raw_comments = raw_comments };
        }

        pub fn excludeStart(self: *Projection, offset: usize, block: bool) void {
            self.record(.ExcludeStart, offset, 0, 0, block);
        }

        pub fn excludeEnding(self: *Projection, end: usize, block: bool) void {
            self.record(.ExcludeEnding, 0, end, 0, block);
        }

        pub fn multilineEnding(self: *Projection, end: usize) void {
            self.record(.MultilineEnding, 0, end, 0, false);
        }

        pub fn boundary(self: *Projection, offset: usize) void {
            self.record(.Boundary, offset, 0, 0, false);
        }

        pub fn list(self: *Projection, start: usize, count: usize) void {
            if (count >= 2) self.record(.List, start, 0, count, false);
        }
        pub fn condition(self: *Projection, span: zx.Span) void {
            self.record(.Condition, span.start, span.end, 0, false);
        }

        pub fn excludeRange(self: *Projection, span: zx.Span) void {
            self.record(.ExcludeRange, span.start, span.end, 0, false);
        }

        fn record(self: *Projection, kind: @FieldType(Op, "kind"), start: usize, end: usize, count: usize, flag: bool) void {
            if (self.failed) return;

            self.ops.append(self.allocator, .{ .kind = kind, .start = start, .end = end, .count = count, .flag = flag }) catch {
                self.failed = true;
            };
        }
    };
    pub const indentation = struct {
        pub const width = 4;

        pub const zx = struct {
            pub fn format(allocator: std.mem.Allocator, text: []const u8, tokens: anytype, comments: anytype) std.mem.Allocator.Error![]u8 {
                return formatAt(allocator, text, tokens, comments, 0);
            }
            pub fn formatAt(allocator: std.mem.Allocator, text: []const u8, tokens: anytype, comments: anytype, base_level: usize) std.mem.Allocator.Error![]u8 {
                var arena = std.heap.ArenaAllocator.init(allocator);

                defer arena.deinit();

                const projection = try Projection.init(arena.allocator(), text, tokens, comments);

                return indent(allocator, text, &projection, base_level);
            }
        };
    };

    const Input = std.meta.Child(generated.Input);
    const ProjectionInput = std.meta.Child(@FieldType(Input, "projection"));
    const RawSpan = std.meta.Child(std.meta.Child(@FieldType(ProjectionInput, "raw_tokens")));
    const Op = std.meta.Child(std.meta.Child(@FieldType(ProjectionInput, "ops")));

    const Options = struct {
        width: usize = 0,
        level: usize = 0,
        indent_only: bool = false,
        prefix: usize = 0,
        suffix: usize = 0,
    };
    pub fn attributeRequired(text: []const u8, level: usize, prefix: usize) bool {
        var storage: [256]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&storage);

        const output = generated.executeValue(fixed.allocator(), .{
            .source = text,
            .newline = "\n",
            .layout = .{ .tokens = &.{}, .width = 0, .level = level, .indent_only = false, .prefix = prefix, .suffix = 0 },
            .check_attribute = true,
            .projection = .{ .source_text = "", .raw_tokens = &.{}, .raw_comments = &.{}, .ops = &.{} },
        }) catch unreachable;

        return output.required;
    }
    fn formatProjected(allocator: std.mem.Allocator, text: []const u8, projection: *const Projection, options: Options, newline: ?[]const u8) std.mem.Allocator.Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();

        const output = generated.executeValue(temporary, .{
            .projection = .{
                .source_text = text,
                .raw_tokens = try borrowRows(RawSpan, temporary, projection.raw_tokens),
                .raw_comments = try borrowRows(RawSpan, temporary, projection.raw_comments),
                .ops = try borrowRows(Op, temporary, projection.ops.items),
            },
            .source = text,
            .newline = newline,
            .layout = .{ .tokens = &.{}, .width = options.width, .level = options.level, .indent_only = options.indent_only, .prefix = options.prefix, .suffix = options.suffix },
            .check_attribute = false,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return allocator.dupe(u8, output.formatted);
    }
    fn borrowRows(comptime Row: type, allocator: std.mem.Allocator, items: []const Row) std.mem.Allocator.Error![]const *const Row {
        const pointers = try allocator.alloc(*const Row, items.len);

        for (items, pointers) |*item, *slot| slot.* = item;

        return pointers;
    }
};

pub const rx = struct {
    const dsl = @import("dsl");
    const generated = @import("lint_rx");
    const width = layout.use_default_width;

    pub fn format(allocator: std.mem.Allocator, text: []const u8, node: dsl.ast.Node) std.mem.Allocator.Error![]u8 {
        return formatView(allocator, text, NodeView{ .node = node });
    }
    pub fn formatView(allocator: std.mem.Allocator, text: []const u8, node: anytype) std.mem.Allocator.Error![]u8 {
        return run(allocator, .Structure, text, node);
    }
    pub fn structure(allocator: std.mem.Allocator, text: []const u8, node: dsl.ast.Node) std.mem.Allocator.Error![]u8 {
        return structureView(allocator, text, NodeView{ .node = node });
    }
    pub fn structureView(allocator: std.mem.Allocator, text: []const u8, node: anytype) std.mem.Allocator.Error![]u8 {
        return run(allocator, .Layout, text, node);
    }
    pub const NodeView = struct {
        const ast = dsl.ast;
        const Self = @This();
        node: ast.Node,
        pub const Attribute = struct {
            name: []const u8,
            offset: usize,
            value_offset: usize,
            raw: ?[]const u8,
            expression: bool,
        };
        pub fn name(self: Self) []const u8 {
            return self.node.name;
        }
        pub fn location(self: Self) ast.Location {
            return self.node.location;
        }
        pub fn attributeCount(self: Self) usize {
            return self.node.attributes.len;
        }

        pub fn attribute(self: Self, index: usize) Attribute {
            const item = self.node.attributes[index];

            return .{ .name = item.name, .offset = item.location.offset, .value_offset = item.value_location.offset, .raw = item.raw_value, .expression = item.kind == .expression };
        }
        pub fn childCount(self: Self) usize {
            return self.node.children.len;
        }

        pub fn children(self: Self) Children {
            return .{ .remaining = self.node.children };
        }
        pub fn whitespaceOnly(self: Self) bool {
            return ast.view(self.node).unexpectedText() == null;
        }

        const Children = struct {
            remaining: []const ast.Node,
            pub fn next(self: *Children) ?Self {
                if (self.remaining.len == 0) return null;

                const node = self.remaining[0];

                self.remaining = self.remaining[1..];

                return .{ .node = node };
            }
        };
    };

    const Input = std.meta.Child(generated.Input);
    const Mode = @FieldType(Input, "mode");
    const NodeItem = std.meta.Child(std.meta.Child(@FieldType(Input, "nodes")));
    const AttributeItem = std.meta.Child(std.meta.Child(@FieldType(Input, "attributes")));

    fn run(allocator: std.mem.Allocator, mode: Mode, text: []const u8, node: anytype) std.mem.Allocator.Error![]u8 {
        const Entry = struct { view: @TypeOf(node), slot: *NodeItem };
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        var nodes: std.ArrayList(*const NodeItem) = .empty;
        var attributes: std.ArrayList(*const AttributeItem) = .empty;
        var queue: std.ArrayList(Entry) = .empty;
        const root_slot = try temporary.create(NodeItem);

        try nodes.append(temporary, root_slot);
        try queue.append(temporary, .{ .view = node, .slot = root_slot });

        var queue_index: usize = 0;

        while (queue_index < queue.items.len) : (queue_index += 1) {
            const current = queue.items[queue_index];
            const location = current.view.location();
            const attr_start = attributes.items.len;
            const attr_count = current.view.attributeCount();

            for (0..attr_count) |index| {
                const attribute = current.view.attribute(index);
                const slot = try temporary.create(AttributeItem);

                slot.* = .{
                    .name = attribute.name,
                    .offset = attribute.offset,
                    .value_offset = attribute.value_offset,
                    .raw_len = if (attribute.raw) |raw| raw.len else 0,
                };

                try attributes.append(temporary, slot);
            }

            const child_start = nodes.items.len;
            var children = current.view.children();

            while (children.next()) |child| {
                const child_slot = try temporary.create(NodeItem);

                try nodes.append(temporary, child_slot);
                try queue.append(temporary, .{ .view = child, .slot = child_slot });
            }

            current.slot.* = .{
                .name = current.view.name(),
                .offset = location.offset,
                .column = location.column,
                .whitespace_only = current.view.whitespaceOnly(),
                .attr_start = attr_start,
                .attr_count = attr_count,
                .child_start = child_start,
                .child_count = nodes.items.len - child_start,
            };
        }

        const output = generated.executeIn(temporary, &.{
            .mode = mode,
            .source = text,
            .source_text = text,
            .width = width,
            .nodes = nodes.items,
            .attributes = attributes.items,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return allocator.dupe(u8, output);
    }
};
