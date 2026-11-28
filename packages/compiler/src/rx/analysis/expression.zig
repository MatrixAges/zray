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

        var parsed = try @import("attribute.zig").parse(allocator, attribute, owner);

        defer parsed.deinit();

        if (parsed.diagnostic()) |issue| return diagnostic(attribute, try issue.clone(allocator));
        if (try @import("attribute.zig").checkStyle(allocator, &parsed)) |issue| return diagnostic(attribute, try issue.clone(allocator));
    }

    var children = node.children();

    while (children.next()) |child| {
        if (try checkValues(allocator, child, owner)) |issue| return issue;
    }

    return null;
}

pub fn compile(allocator: std.mem.Allocator, path: []const u8, attribute: rx.ast.Attribute, options: frontend.expressions.Options) std.mem.Allocator.Error!Result {
    var parsed = try @import("attribute.zig").parse(allocator, attribute, path);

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
    const generated = @import("rx_options").generated_graph;

    pub const Selection = struct {
        bindings: Bindings,
        positions: ?[]const u32 = null,
    };
    pub fn select(allocator: std.mem.Allocator, parsed: *const ParseResult, bindings: Bindings, facts: []const []const u8) std.mem.Allocator.Error!Selection {
        const names = bindings.names;

        if (names.len < 2 or parsed.diagnostic() != null) return .{ .bindings = bindings };

        const positions = switch (parsed.*) {
            .native => |result| try native(allocator, result.value.parsed.expression, names, facts),
            .indexed => |result| if (frontend.ExpressionInput.indexed_enabled) block: {
                if (comptime generated) return indexed(allocator, result, bindings, facts);

                const view = try result.view(allocator);

                break :block try indexSeed(allocator, view, names, facts);
            } else unreachable,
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
    fn indexSeed(allocator: std.mem.Allocator, view: frontend.ExpressionInput.View, names: []const []const u8, facts: []const []const u8) std.mem.Allocator.Error![]const u32 {
        var selected: std.ArrayList(u32) = .empty;
        const paths = frontend.binding_path;

        for (names, 0..) |name, index| {
            const found = for (0..view.storage.expressions.nodes.len) |node| {
                if (paths.matches(view.expression(node), name)) break true;
            } else for (facts) |fact| {
                if (name.len <= fact.len and paths.overlaps(name, fact)) break true;
            } else false;

            if (found) try selected.append(allocator, @intCast(index));
        }

        return selected.items;
    }
};
