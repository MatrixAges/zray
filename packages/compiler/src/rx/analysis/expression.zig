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

    if (comptime @hasDecl(@TypeOf(node), "schemaChildren")) return @import("expression/check.zig").run(allocator, node, owner);

    for (0..node.attributeCount()) |index| {
        const attribute = node.schemaAttribute(index);

        if (attribute.kind != .expression) continue;
        if (rx.isTypeAttribute(node.name(), attribute.name)) continue;
        if (try checkAttribute(allocator, attribute, owner)) |issue| return issue;
    }

    var children = node.children();

    while (children.next()) |child| {
        if (try checkValues(allocator, child, owner)) |issue| return issue;
    }

    return null;
}

fn tryFastPath(allocator: std.mem.Allocator, source: []const u8, owner: []const u8, comptime borrowed: bool) std.mem.Allocator.Error!?struct { result: frontend.ExpressionInput.Result, is_list: bool } {
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxFastPathExpression", "rx_fast_path_expression");
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const alloc = arena.allocator();
    const owned_source = if (borrowed) source else try alloc.dupe(u8, source);
    const owned_name = if (borrowed) owner else try alloc.dupe(u8, owner);

    const out = rule.executeIn(alloc, owned_source) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (!out.matched) {
        arena.deinit();

        return null;
    }

    return .{ .result = .{ .indexed = .{ .arena = arena, .syntax_arena = zx.Arena.init(allocator), .source = owned_source, .file_name = owned_name, .output = out.expression.?, .order_words = out.order.?.* } }, .is_list = out.is_list };
}

pub fn checkAttribute(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8) std.mem.Allocator.Error!?Diagnostic {
    if (attribute.kind == .expression) if (try tryFastPath(allocator, attribute.value, owner, true)) |matched| {
        var parsed = matched.result;

        defer parsed.deinit();

        if (!matched.is_list) return null;

        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const view = try parsed.indexed.view(scratch.allocator());
        const issue = @import("lint").checkReadableExpression(parsed.indexed.source, view.expression(parsed.indexed.output.result)) orelse return null;

        return diagnostic(attribute, try issue.clone(allocator));
    };

    var parsed = try Attribute.readInput(allocator, attribute, owner, true);

    defer parsed.deinit();

    const issue = parsed.diagnostic() orelse try Attribute.validate(allocator, &parsed, true) orelse return null;

    return diagnostic(attribute, try issue.clone(allocator));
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
    const arena = analyzed.arena.allocator();

    try relocate(arena, attribute, &program);

    return .{ .arena = analyzed.arena, .value = .{ .ir = program } };
}

fn relocate(arena: std.mem.Allocator, attribute: rx.ast.Attribute, program: *zx.ir.Program) std.mem.Allocator.Error!void {
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxRelocateExpressionSpans", "rx_relocate_expression_spans");

    const result = rule.executeIn(arena, &.{
        .raw = attribute.raw_value orelse &.{},
        .decoded = if (attribute.raw_value != null) attribute.value else "",
        .expression = attribute.kind == .expression,
        .start = attribute.value_location.offset,
        .expressions = program.expressions.spans,
        .symbols = &.{ .starts = program.symbols.span_start, .ends = program.symbols.span_end },
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    program.expressions.spans = result.expressions;
    program.symbols.span_start = result.symbols.starts;
    program.symbols.span_end = result.symbols.ends;

    return;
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

        return switch (parsed.*) {
            .native => |result| switch (result.value.parsed.analysis) {
                .literal => indexed(allocator, "", &.{}, bindings, facts),
                .indexed => |output| indexed(allocator, result.value.parsed.source, output.expressions.nodes, bindings, facts),
            },
            .indexed => |result| indexed(allocator, result.source, result.output.expressions.nodes, bindings, facts),
        };
    }
    fn indexed(allocator: std.mem.Allocator, source: []const u8, nodes: frontend.binding_path.IndexedNodes, bindings: Bindings, facts: []const []const u8) std.mem.Allocator.Error!Selection {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxExpressionScope", "rx_expression_scope");

        const request: std.meta.Child(rule.Input) = .{
            .source = source,
            .nodes = zx.columns.slice(@FieldType(std.meta.Child(rule.Input), "nodes"), nodes),
            .names = bindings.names,
            .types = @ptrCast(bindings.types),
            .facts = facts,
        };

        const selected = zx.columns.invoke(rule.executeIn, allocator, &request) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        return .{ .bindings = .{ .names = selected.names, .types = @ptrCast(selected.types) }, .positions = selected.positions };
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
        if (attribute.kind == .expression) {
            if (try tryFastPath(allocator, attribute.value, owner, borrowed)) |matched| return matched.result;
        }

        var result = try readInput(allocator, attribute, owner, borrowed);

        errdefer result.deinit();

        if (result.diagnostic() != null) return result;

        if (try validate(allocator, &result, false)) |issue| {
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
    fn readInput(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8, comptime borrowed: bool) std.mem.Allocator.Error!frontend.ExpressionInput.Result {
        var result: frontend.ExpressionInput.Result = switch (attribute.kind) {
            .string => .{ .native = try frontend.stringExpression(allocator, attribute.value, owner) },
            .expression => if (borrowed)
                try frontend.parseBorrowedExpressionInput(allocator, attribute.value, owner)
            else
                try frontend.parseExpressionInput(allocator, attribute.value, owner),
        };

        errdefer result.deinit();

        {
            if (result == .indexed) try result.indexed.prepareOrder();
        }

        return result;
    }
    fn validate(allocator: std.mem.Allocator, input: *const frontend.ExpressionInput.Result, comptime readable: bool) std.mem.Allocator.Error!?zx.Diagnostic {
        return switch (input.*) {
            .native => |result| native: {
                const parsed = result.value.parsed;

                break :native ValuePolicy.validateValue(parsed.expression) orelse lint.checkRxExpression(parsed.expression) orelse
                    if (readable) lint.checkReadableExpression(parsed.source, parsed.expression) else null;
            },
            .indexed => |result| block: {
                var scratch = std.heap.ArenaAllocator.init(allocator);

                defer scratch.deinit();

                const view = try result.view(scratch.allocator());

                break :block try ValuePolicy.indexed(scratch.allocator(), &view, result.output.result) orelse
                    if (readable) lint.checkReadableExpression(result.source, view.expression(result.output.result)) else null;
            },
        };
    }
    pub const ValuePolicy = struct {
        const syntax = zx.syntax.borrow;
        const object_selection = frontend.object_selection;
        pub const message = "RX values cannot contain calls or callbacks; move logic to ZX and use Call.fn or Call.module";
        pub fn indexed(allocator: std.mem.Allocator, view: *const frontend.ExpressionInput.View, root: u64) std.mem.Allocator.Error!?zx.Diagnostic {
            const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxValuePolicy", "rx_value_policy");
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

            const result = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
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
                .pipeline, .lambda, .state_block, .capture, .propagate, .task, .await_task, .cancel_task => return .{ .code = .unsupported, .span = expression.span, .message = message },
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

pub const Condition = struct {
    const syntax = zx.syntax.borrow;

    pub const Facts = struct {
        allocator: std.mem.Allocator,
        bindings: []const []const u8,
        implicit_input: bool = false,
        facts: *std.ArrayList([]const u8),
    };
    pub fn boolean(parsed: *const frontend.ExpressionInput.Result) ?bool {
        if (parsed.diagnostic() != null) return null;

        return switch (parsed.*) {
            .native => |result| if (result.value.parsed.expression.value == .boolean) result.value.parsed.expression.value.boolean else null,
            .indexed => |result| block: {
                const root = result.output.expressions.nodes[@intCast(result.output.result)];

                if (root.kind == .Boolean) break :block root.flag;
                if (root.kind == .Identifier or root.kind == .Field or root.kind == .Null or root.kind == .List or root.kind == .Number or root.kind == .String or root.kind == .Object) break :block null;

                const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxConditionWalk", "rx_condition_walk");
                const Input = std.meta.Child(rule.Input);
                var buffer: [2048]u8 = undefined;
                var scratch = std.heap.FixedBufferAllocator.init(&buffer);

                const value = rule.executeIn(scratch.allocator(), &.{
                    .source = result.source,
                    .nodes = zx.columns.slice(@FieldType(Input, "nodes"), result.output.expressions.nodes),
                    .names = &.{},
                    .implicit_input = false,
                    .condition = result.output.result,
                    .truth = false,
                }) catch unreachable;

                break :block value.boolean;
            },
        };
    }

    pub fn assumeParsed(allocator: std.mem.Allocator, parsed: *const frontend.ExpressionInput.Result, present: bool, scope: Facts) zx.Error!void {
        switch (parsed.*) {
            .native => |result| switch (result.value.parsed.analysis) {
                .literal => {},
                .indexed => |output| try assumeIndexed(allocator, result.value.parsed.source, output.expressions.nodes, output.result, present, scope),
            },
            .indexed => |result| try assumeIndexed(allocator, result.source, result.output.expressions.nodes, result.output.result, present, scope),
        }
    }
    pub fn assumeValue(allocator: std.mem.Allocator, expression: anytype, present: bool, scope: Facts) zx.Error!void {
        if (comptime @TypeOf(expression) == *const zx.ast.Expression) return;

        const context = expression.context;

        return assumeIndexed(allocator, context.source, context.storage.expressions.nodes, expression.index, present, scope);
    }
    fn assumeIndexed(allocator: std.mem.Allocator, source: []const u8, nodes: frontend.binding_path.IndexedNodes, index: u64, present: bool, scope: Facts) zx.Error!void {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxConditionWalk", "rx_condition_walk");

        const outcome = rule.executeIn(scratch.allocator(), &.{
            .source = source,
            .nodes = zx.columns.slice(@FieldType(std.meta.Child(rule.Input), "nodes"), nodes),
            .names = scope.bindings,
            .implicit_input = scope.implicit_input,
            .condition = index,
            .truth = present,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        try scope.facts.ensureUnusedCapacity(scope.allocator, outcome.borrowed.len + outcome.rendered.len);

        scope.facts.appendSliceAssumeCapacity(outcome.borrowed);

        for (outcome.rendered) |text| scope.facts.appendAssumeCapacity(try scope.allocator.dupe(u8, text));
    }
    pub const Cases = struct {
        const Case = @import("project/flow.zig").Case;
        const Parsed = frontend.ExpressionInput.Result;
        const boolean_domain_size = 2;
        const Coverage = struct { stopped: bool, remaining: ?bool };
        const Self = @This();
        allocator: std.mem.Allocator,
        owner: []const u8,
        pending: std.ArrayList(Parsed) = .empty,
        taken: usize = 0,
        coverage: Coverage = .{ .stopped = false, .remaining = null },
        pub fn deinit(self: *Self) void {
            for (self.pending.items[self.taken..]) |*parsed| parsed.deinit();

            self.pending.deinit(self.allocator);
        }

        pub fn label(self: *Self, attribute: rx.ast.Attribute) std.mem.Allocator.Error!Parsed {
            if (self.taken == self.pending.items.len) return Attribute.parseBorrowed(self.allocator, attribute, self.owner);

            const parsed = self.pending.items[self.taken];

            self.taken += 1;

            return parsed;
        }
        pub fn observe(self: *Self, truth: ?bool) void {
            if (self.coverage.stopped) return;

            const next = if (truth) |value| !value else null;
            const stopped = next == null or (self.coverage.remaining != null and self.coverage.remaining != next);

            self.coverage = .{ .stopped = stopped, .remaining = if (stopped) null else next };
        }
        /// Look ahead only while every explicit label may exclude the same boolean value.
        /// Retain a boolean domain's worth of labels for normal analysis in source order.
        /// A run of repeated labels can still be scanned without retaining its syntax.
        pub fn remaining(self: *Self, rest: []const Case) std.mem.Allocator.Error!?bool {
            for (rest) |case| {
                if (self.coverage.stopped) break;

                const attribute = case.label.attribute() orelse continue;

                self.observe(try self.lookAhead(attribute));
            }

            self.coverage.stopped = true;

            return self.coverage.remaining;
        }
        pub fn lookAhead(self: *Self, attribute: rx.ast.Attribute) std.mem.Allocator.Error!?bool {
            const retain = self.pending.items.len < boolean_domain_size;

            if (retain) try self.pending.ensureTotalCapacityPrecise(self.allocator, boolean_domain_size);

            var parsed = try Attribute.parseBorrowed(self.allocator, attribute, self.owner);
            const truth = boolean(&parsed);

            if (retain) {
                self.pending.appendAssumeCapacity(parsed);
            } else {
                parsed.deinit();
            }

            return truth;
        }
    };
};
