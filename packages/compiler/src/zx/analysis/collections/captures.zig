const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const syntax = zx.syntax.borrow;
const Analyzer = @import("../analyzer.zig");
const Self = @This();
pub const Binding = struct { source: ir.SymbolId, target: ir.SymbolId, value: ir.ExprId };

start: usize,
floor: usize,
parent: ?*Self,
bindings: std.ArrayList(Binding) = .empty,
pub fn resolve(self: *Self, analyzer: *Analyzer, name: zx.ast.Name) zx.Error!?ir.SymbolId {
    var index = self.start;

    while (index > self.floor) {
        index -= 1;

        const source = analyzer.active.items[index];

        if (std.mem.eql(u8, analyzer.symbols.at(@backingInt(source)).name, name.text)) return try self.capture(analyzer, source, name.span);
    }

    if (self.parent) |parent| {
        if (try parent.resolve(analyzer, name)) |source| return try self.capture(analyzer, source, name.span);
    }

    return null;
}

pub fn bySymbol(self: *Self, analyzer: *Analyzer, owner: ?*Self, source: ir.SymbolId, span: zx.Span) zx.Error!?ir.SymbolId {
    if (self == owner) return source;

    const parent_symbol = if (self.parent) |parent| try parent.bySymbol(analyzer, owner, source, span) else if (owner == null) source else null;

    return if (parent_symbol) |symbol| try self.capture(analyzer, symbol, span) else null;
}

pub fn cachedSymbol(self: *const Self, owner: ?*Self, source: ir.SymbolId) ?ir.SymbolId {
    if (self == owner) return source;

    const parent_symbol = if (self.parent) |parent| parent.cachedSymbol(owner, source) else if (owner == null) source else null;
    const symbol = parent_symbol orelse return null;

    for (self.bindings.items) |binding| if (binding.source == symbol) return binding.target;

    return null;
}

fn capture(self: *Self, analyzer: *Analyzer, source: ir.SymbolId, span: zx.Span) zx.Error!ir.SymbolId {
    for (self.bindings.items) |binding| if (binding.source == source) return binding.target;

    const value = try @import("../analyzer.zig").Refinement.reference(analyzer, source, span);
    const type_id = analyzer.node(value).type_id;

    if (analyzer.types.get(type_id) == .task) return analyzer.reporter.fail(.ownership, span, "collection callbacks cannot repeatedly consume a captured task handle");

    const target: ir.SymbolId = @fromBackingInt(@intCast(analyzer.symbols.count()));

    try analyzer.symbols.append(analyzer.allocator, .{ .name = try analyzer.allocator.dupe(u8, analyzer.symbols.at(@backingInt(source)).name), .type_id = type_id, .span = span, .ownership = .borrowed });
    try self.bindings.append(analyzer.allocator, .{ .source = source, .target = target, .value = value });

    return target;
}

pub const Callback = struct { parameters: []const ir.SymbolId, captures: []const Binding, body: ir.ExprId };

pub fn analyzeCallback(analyzer: *Analyzer, source: anytype, parameter_types: []const ir.TypeId, expected: ?ir.TypeId) zx.Error!Callback {
    if (syntax.value(source) != .lambda) return analyzer.reporter.fail(.type_mismatch, source.span, "collection callback must be an inline lambda");

    const lambda = syntax.value(source).lambda;

    if (lambda.parameters.len > parameter_types.len) return analyzer.reporter.fail(.type_mismatch, source.span, "too many collection callback parameters");

    const start = analyzer.active.items.len;
    const floor = analyzer.scope_floor;
    const parent = analyzer.collection_captures;
    var captures = Self{ .start = start, .floor = floor, .parent = parent };

    analyzer.scope_floor = start;
    analyzer.collection_captures = &captures;
    analyzer.lambda_depth += 1;

    defer {
        analyzer.active.shrinkRetainingCapacity(start);

        analyzer.scope_floor = floor;
        analyzer.collection_captures = parent;
        analyzer.lambda_depth -= 1;
    }

    const parameters = try analyzer.allocator.alloc(ir.SymbolId, lambda.parameters.len);

    for (parameters, 0..) |*parameter, index| {
        parameter.* = try analyzer.bind(syntax.item(lambda.parameters, index), parameter_types[index], start);

        const contains_list = @import("../types/construct_seed.zig").containsList(&analyzer.types, parameter_types[index]);

        analyzer.symbols.ownership.items[@backingInt(parameter.*)] = if (contains_list) .Borrowed else .Copy;
    }

    const body = try analyzer.expression(lambda.body, expected);

    return .{ .parameters = parameters, .captures = try captures.bindings.toOwnedSlice(analyzer.allocator), .body = body };
}
