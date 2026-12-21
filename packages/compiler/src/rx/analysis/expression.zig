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

fn mapFacadeErr(err: anyerror) rx.HostError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };
}

fn collectValueAttributes(scratch: std.mem.Allocator, input: anytype) rx.HostError!struct { node: @TypeOf(rx.ast.view(input)), items: zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCheckValueAttributes", "rx_check_value_attributes").Output } {
    const node = rx.ast.view(input);
    const raw = @TypeOf(node) == rx.ast.View;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCheckValueAttributes", "rx_check_value_attributes");
    const Input = rule.ValueInput;
    const Tree = zx.facade.DerefOne(@FieldType(Input, "tree"));
    const view = if (raw) {} else node.schemaChildren();
    const layout = if (raw) comptime rx.astLayout(zx.facade.DerefOne(@typeInfo(@FieldType(Tree, "layout")).optional.child)) else {};
    const tree: Tree = if (raw) .{ .layout = layout, .source = "", .decoded = "", .nodes = &.{}, .attributes = &.{}, .first = &.{}, .next = &.{} } else .{ .layout = null, .source = view.source, .decoded = view.decoded, .nodes = zx.columns.slice(@FieldType(Tree, "nodes"), view.nodes), .attributes = zx.columns.slice(@FieldType(Tree, "attributes"), view.attributes), .first = view.first, .next = view.next };
    const root_val: zx.facade.DerefOne(@FieldType(Input, "root")) = if (raw) .{ .rows = std.mem.asBytes(&node.node), .head = 0 } else .{ .rows = &.{}, .head = node.index + 1 };
    const items = rule.executeCanonical(scratch, .{ .tree = tree, .root = root_val }) catch |err| return mapFacadeErr(err);

    return .{ .node = node, .items = items };
}

inline fn readAttribute(node: anytype, item: anytype) rx.ast.Attribute {
    return if (comptime @TypeOf(node) == rx.ast.View)
        @import("project/flow.zig").borrow(rx.ast.Attribute, item.bytes).*
    else
        node.schemaNode(@intCast(item.node - 1)).schemaAttribute(@intCast(item.attribute));
}

pub fn checkValues(allocator: std.mem.Allocator, input: anytype, owner: []const u8) rx.HostError!?Diagnostic {
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const found = try collectValueAttributes(scratch.allocator(), input);

    for (found.items) |item| {
        if (try checkAttribute(allocator, readAttribute(found.node, item), owner)) |issue| return issue;
    }

    return null;
}

pub fn collectShortcuts(allocator: std.mem.Allocator, input: anytype, owner: []const u8) rx.HostError![]Diagnostic {
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const found = try collectValueAttributes(scratch.allocator(), input);
    var out: std.ArrayList(Diagnostic) = .empty;

    for (found.items) |item| {
        const attribute = readAttribute(found.node, item);

        if (attribute.kind == .string) continue;

        var parsed = try parseAttr(allocator, attribute, owner, true);

        defer parsed.arena.deinit();

        if (parsed.diagnostic != null or parsed.expression == null) continue;

        const view = frontend.ExpressionInput.View.init(parsed.source, parsed.expression.?);

        for (try @import("lint").source.collectIndexedExpressionShortcuts(allocator, parsed.source, view.expression(parsed.expression.?.result))) |w| {
            try out.append(allocator, diagnostic(attribute, .{ .code = .style, .span = w.span, .message = w.message }));
        }
    }

    return out.toOwnedSlice(allocator);
}

fn parseAttr(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8, comptime borrowed: bool) rx.HostError!struct {
    arena: std.heap.ArenaAllocator,
    source: []const u8,
    name: []const u8,
    fast_path: bool,
    is_list: bool,
    diagnostic: ?zx.Diagnostic,
    expression: ?@FieldType(frontend.ExpressionInput.Indexed, "output"),
} {
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxParseExpressionAttr", "rx_parse_expression_attr");
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const alloc = arena.allocator();
    const owned_source = if (borrowed) attribute.value else try alloc.dupe(u8, attribute.value);
    const owned_name = if (borrowed) owner else try alloc.dupe(u8, owner);

    const out = rule.executeCanonical(alloc, .{
        .raw_value = null,
        .value = owned_source,
        .value_offset = attribute.value_location.offset,
        .is_expression = true,
    }) catch |err| return mapFacadeErr(err);

    const diag: ?zx.Diagnostic = if (out.attr.kind == .Diagnostic) .{
        .code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), out.attr.diag_code.?) orelse unreachable,
        .span = .{ .start = @intCast(out.attr.span_start), .end = @intCast(out.attr.span_end) },
        .message = out.attr.diag_message.?,
    } else null;

    return .{
        .arena = arena,
        .source = owned_source,
        .name = owned_name,
        .fast_path = out.fast_path,
        .is_list = out.is_list,
        .diagnostic = diag,
        .expression = out.expression,
    };
}

pub fn checkAttribute(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8) rx.HostError!?Diagnostic {
    if (attribute.kind == .string) return null;

    var parsed = try parseAttr(allocator, attribute, owner, true);

    defer parsed.arena.deinit();

    if (parsed.diagnostic) |issue| return diagnostic(attribute, try issue.clone(allocator));
    if (parsed.fast_path and !parsed.is_list) return null;

    const output = parsed.expression.?;
    const view = frontend.ExpressionInput.View.init(parsed.source, output);
    const issue = @import("lint").checkReadableExpression(parsed.source, view.expression(output.result)) orelse return null;

    return diagnostic(attribute, try issue.clone(allocator));
}

pub fn compile(allocator: std.mem.Allocator, path: []const u8, attribute: rx.ast.Attribute, options: frontend.expressions.Options) rx.HostError!Result {
    var parsed = try Attribute.parse(allocator, attribute, path);

    defer parsed.deinit();

    return compileParsed(allocator, &parsed, attribute, options, false);
}

pub fn compileParsed(allocator: std.mem.Allocator, parsed: *const frontend.ExpressionInput.Result, attribute: rx.ast.Attribute, options: frontend.expressions.Options, comptime linking: bool) rx.HostError!Result {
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

fn relocate(arena: std.mem.Allocator, attribute: rx.ast.Attribute, program: *zx.ir.Program) rx.HostError!void {
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxRelocateExpressionSpans", "rx_relocate_expression_spans");
    const SymbolsField = @FieldType(rule.ValueInput, "symbols");
    const symbols_val: zx.facade.DerefOne(SymbolsField) = .{ .starts = program.symbols.span_start, .ends = program.symbols.span_end };

    const result = rule.executeCanonical(arena, .{
        .raw = attribute.raw_value orelse &.{},
        .decoded = if (attribute.raw_value != null) attribute.value else "",
        .expression = attribute.kind == .expression,
        .start = attribute.value_location.offset,
        .expressions = program.expressions.spans,
        .symbols = symbols_val,
    }) catch |err| return mapFacadeErr(err);

    program.expressions.spans = result.expressions;
    program.symbols.span_start = result.symbols.starts;
    program.symbols.span_end = result.symbols.ends;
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
    pub const Extra = struct {
        names: []const []const u8,
        types: []const zx.ir.TypeId,
        positions: []const u32,
        sym_ids: []u32,
    };
    pub fn selectWithExtra(allocator: std.mem.Allocator, parsed: ?*const ParseResult, bindings: Bindings, facts: []const []const u8, extra: Extra) rx.HostError!Selection {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxExpressionSelectExtra", "rx_expression_select_extra");
        const expr = if (parsed) |p| (if (p.diagnostic() == null) extractIndexed(p) else null) else null;

        const out = rule.executeCanonical(allocator, .{
            .has_parsed = parsed != null,
            .has_diagnostic = if (parsed) |p| p.diagnostic() != null else false,
            .source = if (expr) |e| e.source else "",
            .nodes = if (expr) |e| zx.columns.slice(@FieldType(rule.ValueInput, "nodes"), e.output.expressions.nodes) else &.{},
            .names = bindings.names,
            .types = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(bindings.types)),
            .facts = facts,
            .extra_names = extra.names,
            .extra_types = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(extra.types)),
            .extra_positions = extra.positions,
        }) catch |err| return mapFacadeErr(err);

        @memcpy(extra.sym_ids, out.sym_ids);

        return .{
            .bindings = .{ .names = out.names, .types = std.mem.bytesAsSlice(zx.ir.TypeId, std.mem.sliceAsBytes(out.types)) },
            .positions = out.positions,
        };
    }
    pub fn resolveContexts(a: std.mem.Allocator, resolved: []const []const u8, b_names: []const []const u8, b_types: []const zx.ir.TypeId, ctx_u32: []u32, ctx_syms: []u32) !?Extra {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxExpressionResolveContexts", "rx_expression_resolve_contexts");

        const out = rule.executeCanonical(a, .{
            .resolved = resolved,
            .names = b_names,
            .types = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(b_types)),
        }) catch |err| return mapFacadeErr(err);

        if (!out.ok) return null;

        @memcpy(ctx_u32, out.types);

        return .{
            .names = out.names,
            .types = std.mem.bytesAsSlice(zx.ir.TypeId, std.mem.sliceAsBytes(out.types)),
            .positions = out.positions,
            .sym_ids = ctx_syms,
        };
    }

    fn extractIndexed(parsed: *const ParseResult) ?struct { source: []const u8, output: *const @FieldType(frontend.ExpressionInput.Indexed, "output") } {
        return switch (parsed.*) {
            .native => |*result| switch (result.value.parsed.analysis) {
                .literal => null,
                .indexed => |*output| .{ .source = result.value.parsed.source, .output = output },
            },
            .indexed => |*result| .{ .source = result.source, .output = &result.output },
        };
    }
    pub fn select(allocator: std.mem.Allocator, parsed: *const ParseResult, bindings: Bindings, facts: []const []const u8) rx.HostError!Selection {
        if (bindings.names.len < 2 or parsed.diagnostic() != null) return .{ .bindings = bindings };

        const expr = extractIndexed(parsed);
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxExpressionScope", "rx_expression_scope");

        const request: rule.ValueInput = .{
            .source = if (expr) |e| e.source else "",
            .nodes = if (expr) |e| zx.columns.slice(@FieldType(rule.ValueInput, "nodes"), e.output.expressions.nodes) else &.{},
            .names = bindings.names,
            .types = @ptrCast(bindings.types),
            .facts = facts,
        };

        const selected = zx.columns.invoke(rule.executeCanonical, allocator, &request) catch |err| return mapFacadeErr(err);

        return .{ .bindings = .{ .names = selected.names, .types = @ptrCast(selected.types) }, .positions = selected.positions };
    }
    pub fn pathText(allocator: std.mem.Allocator, parsed: *const ParseResult) std.mem.Allocator.Error!?[]const u8 {
        const expr = extractIndexed(parsed) orelse return null;
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxExpressionPathText", "rx_expression_path_text");

        return rule.executeCanonical(allocator, .{
            .source = expr.source,
            .nodes = zx.columns.slice(@FieldType(rule.ValueInput, "nodes"), expr.output.expressions.nodes),
            .root = expr.output.result,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            else => unreachable,
        };
    }
};

pub const Attribute = struct {
    pub fn parse(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8) rx.HostError!frontend.ExpressionInput.Result {
        return parseWithOwnership(allocator, attribute, owner, false);
    }
    pub fn parseBorrowed(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8) rx.HostError!frontend.ExpressionInput.Result {
        return parseWithOwnership(allocator, attribute, owner, true);
    }

    fn parseWithOwnership(allocator: std.mem.Allocator, attribute: rx.ast.Attribute, owner: []const u8, comptime borrowed: bool) rx.HostError!frontend.ExpressionInput.Result {
        if (attribute.kind == .string) return .{ .native = try frontend.stringExpression(allocator, attribute.value, owner) };

        var parsed = try parseAttr(allocator, attribute, owner, borrowed);

        errdefer parsed.arena.deinit();

        if (parsed.diagnostic) |issue| {
            return .{ .native = .{ .arena = parsed.arena, .value = .{ .diagnostic = issue } } };
        }

        return .{ .indexed = .{ .arena = parsed.arena, .syntax_arena = zx.Arena.init(allocator), .source = parsed.source, .file_name = parsed.name, .output = parsed.expression.? } };
    }
};

pub const Condition = struct {
    pub const Facts = struct {
        allocator: std.mem.Allocator,
        bindings: []const []const u8,
        implicit_input: bool = false,
        facts: *std.ArrayList([]const u8),
    };

    const WalkRule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxConditionWalk", "rx_condition_walk");

    fn walkCondition(scratch: std.mem.Allocator, source: []const u8, nodes: anytype, index: u64, names: []const []const u8, implicit_input: bool, truth: bool) zx.Error!WalkRule.Output {
        return WalkRule.executeCanonical(scratch, .{
            .source = source,
            .nodes = if (@TypeOf(nodes) == @TypeOf(&.{})) &.{} else zx.columns.slice(@FieldType(WalkRule.ValueInput, "nodes"), nodes),
            .names = names,
            .implicit_input = implicit_input,
            .condition = index,
            .truth = truth,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };
    }

    pub fn boolean(parsed: *const frontend.ExpressionInput.Result) ?bool {
        if (parsed.diagnostic() != null) return null;

        return switch (parsed.*) {
            .native => |result| if (result.value.parsed.expression.value == .boolean) result.value.parsed.expression.value.boolean else null,
            .indexed => |result| block: {
                const root = result.output.expressions.nodes[@intCast(result.output.result)];

                if (root.kind == .Boolean) break :block root.flag;
                if (root.kind == .Identifier or root.kind == .Field or root.kind == .Null or root.kind == .List or root.kind == .Number or root.kind == .String or root.kind == .Object or root.kind == .Map) break :block null;

                var buffer: [2048]u8 = undefined;
                var scratch = std.heap.FixedBufferAllocator.init(&buffer);

                break :block (walkCondition(scratch.allocator(), result.source, result.output.expressions.nodes, result.output.result, &.{}, false, false) catch unreachable).boolean;
            },
        };
    }

    pub fn assumeParsed(allocator: std.mem.Allocator, parsed: *const frontend.ExpressionInput.Result, present: bool, scope: Facts) zx.Error!void {
        const expr = Scope.extractIndexed(parsed) orelse return;
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const outcome = try walkCondition(scratch.allocator(), expr.source, expr.output.expressions.nodes, expr.output.result, scope.bindings, scope.implicit_input, present);

        try scope.facts.ensureUnusedCapacity(scope.allocator, outcome.borrowed.len + outcome.rendered.len);

        scope.facts.appendSliceAssumeCapacity(outcome.borrowed);

        for (outcome.rendered) |text| scope.facts.appendAssumeCapacity(try scope.allocator.dupe(u8, text));
    }
};
