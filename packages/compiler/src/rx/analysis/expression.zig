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

    const items = rule.executeCanonical(scratch, .{ .tree = tree, .root = root_val }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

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
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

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
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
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
    pub const Extra = struct {
        names: []const []const u8,
        types: []const zx.ir.TypeId,
        positions: []const u32,
        sym_ids: []u32,
    };
    pub fn selectWithExtra(allocator: std.mem.Allocator, parsed: ?*const ParseResult, bindings: Bindings, facts: []const []const u8, extra: Extra) rx.HostError!Selection {
        const base: Selection = if (parsed) |p| try select(allocator, p, bindings, facts) else .{ .bindings = .{} };
        const base_n = base.bindings.names.len;
        const names, const types, const pos = .{ try allocator.alloc([]const u8, base_n + extra.names.len), try allocator.alloc(zx.ir.TypeId, base_n + extra.names.len), try allocator.alloc(u32, base_n + extra.names.len) };

        @memcpy(names[0..base_n], base.bindings.names);
        @memcpy(types[0..base_n], base.bindings.types);

        if (base.positions) |sp| @memcpy(pos[0..base_n], sp) else for (0..base_n) |i| pos[i] = @intCast(i);

        var n = base_n;

        for (extra.names, extra.types, extra.positions, extra.sym_ids) |en, et, ep, *sid| {
            if (for (names[0..n], 0..) |nm, k| {
                if (std.mem.eql(u8, nm, en)) break k;
            } else null) |idx| {
                sid.* = @intCast(idx + 1);
            } else {
                names[n], types[n], pos[n], sid.*, n = .{ en, et, ep, @intCast(n + 1), n + 1 };
            }
        }

        return .{ .bindings = .{ .names = names[0..n], .types = types[0..n] }, .positions = pos[0..n] };
    }
    pub fn resolveContexts(a: std.mem.Allocator, resolved: []const []const u8, b_names: []const []const u8, b_types: []const zx.ir.TypeId, ctx_u32: []u32, ctx_syms: []u32) !?Extra {
        const names, const raw, const pos = .{ try a.alloc([]const u8, resolved.len), try a.alloc(zx.ir.TypeId, resolved.len), try a.alloc(u32, resolved.len) };

        for (resolved, 0..) |bname, k| {
            var i = b_names.len;

            const idx = while (i > 0) {
                i -= 1;

                if (std.mem.eql(u8, b_names[i], bname)) break i;
            } else return null;

            names[k], raw[k], ctx_u32[k], pos[k] = .{ bname, b_types[idx], @backingInt(b_types[idx]), @intCast(idx) };
        }

        return .{ .names = names, .types = raw, .positions = pos, .sym_ids = ctx_syms };
    }
    pub fn select(allocator: std.mem.Allocator, parsed: *const ParseResult, bindings: Bindings, facts: []const []const u8) rx.HostError!Selection {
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
    fn indexed(allocator: std.mem.Allocator, source: []const u8, nodes: anytype, bindings: Bindings, facts: []const []const u8) rx.HostError!Selection {
        const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxExpressionScope", "rx_expression_scope");

        const request: rule.ValueInput = .{
            .source = source,
            .nodes = if (@TypeOf(nodes) == @TypeOf(&.{})) &.{} else zx.columns.slice(@FieldType(rule.ValueInput, "nodes"), nodes),
            .names = bindings.names,
            .types = @ptrCast(bindings.types),
            .facts = facts,
        };

        const selected = zx.columns.invoke(rule.executeCanonical, allocator, &request) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        return .{ .bindings = .{ .names = selected.names, .types = @ptrCast(selected.types) }, .positions = selected.positions };
    }
    pub fn pathText(allocator: std.mem.Allocator, parsed: *const ParseResult) std.mem.Allocator.Error!?[]const u8 {
        return switch (parsed.*) {
            .native => |result| switch (result.value.parsed.analysis) {
                .literal => null,
                .indexed => |out| indexedPath(allocator, result.value.parsed.source, out.expressions.nodes, out.result),
            },
            .indexed => |result| indexedPath(allocator, result.source, result.output.expressions.nodes, result.output.result),
        };
    }
    fn indexedPath(allocator: std.mem.Allocator, source: []const u8, nodes: anytype, root: u64) std.mem.Allocator.Error!?[]const u8 {
        var reversed: std.ArrayList([]const u8) = .empty;

        defer reversed.deinit(allocator);

        var cur = root;

        while (true) {
            const node = nodes[@intCast(cur)];

            if (node.kind != .Identifier and node.kind != .Field) return null;
            try reversed.append(allocator, source[node.name.start..node.name.end]);
            if (node.kind == .Identifier) break;

            cur = node.first;
        }

        std.mem.reverse([]const u8, reversed.items);

        return try std.mem.join(allocator, ".", reversed.items);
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
        switch (parsed.*) {
            .native => |result| switch (result.value.parsed.analysis) {
                .literal => {},
                .indexed => |output| try assumeIndexed(allocator, result.value.parsed.source, output.expressions.nodes, output.result, present, scope),
            },
            .indexed => |result| try assumeIndexed(allocator, result.source, result.output.expressions.nodes, result.output.result, present, scope),
        }
    }
    fn assumeIndexed(allocator: std.mem.Allocator, source: []const u8, nodes: anytype, index: u64, present: bool, scope: Facts) zx.Error!void {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const outcome = try walkCondition(scratch.allocator(), source, nodes, index, scope.bindings, scope.implicit_input, present);

        try scope.facts.ensureUnusedCapacity(scope.allocator, outcome.borrowed.len + outcome.rendered.len);

        scope.facts.appendSliceAssumeCapacity(outcome.borrowed);

        for (outcome.rendered) |text| scope.facts.appendAssumeCapacity(try scope.allocator.dupe(u8, text));
    }
};
