const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
const ir = zx.ir;
const Builder = @import("collections/builder.zig");
const Analyzer = @import("analyzer.zig");

pub fn bind(self: *Analyzer, name: zx.ast.Name, type_id: zx.ir.TypeId) zx.Error!void {
    if (type_id == @import("types.zig").scalarId(.void)) return self.reporter.fail(.type_mismatch, name.span, "expression bindings cannot have type void");
    try validateName(self, name);

    const id: zx.ir.SymbolId = @fromBackingInt(@intCast(self.symbols.count()));

    try self.symbols.append(self.allocator, .{ .name = try self.allocator.dupe(u8, name.text), .type_id = type_id, .span = name.span });
    try self.active.append(self.allocator, id);
    try self.expression_bindings.append(self.allocator, id);
}

pub fn lookup(self: *const Analyzer, expression: anytype) ?zx.ir.SymbolId {
    var root = expression;

    while (syntax.value(root) == .field) root = syntax.value(root).field.target;
    if (syntax.value(root) != .identifier) return null;

    for (self.expression_bindings.items) |id| {
        const symbol = self.symbols.at(@backingInt(id));

        if (self.lookup(syntax.value(root).identifier.text)) |local| {
            if (local != id) continue;
        }

        if (matches(expression, symbol.name)) return id;
    }

    return null;
}

pub const matches = @import("binding_path.zig").matches;

pub fn bindUnit(self: *Analyzer, name: zx.ast.Name) zx.Error!void {
    try validateName(self, name);
    try self.expression_units.append(self.allocator, try self.allocator.dupe(u8, name.text));
}

pub fn unit(self: *const Analyzer, expression: anytype) bool {
    var root = expression;

    while (syntax.value(root) == .field) root = syntax.value(root).field.target;
    if (syntax.value(root) != .identifier or self.lookup(syntax.value(root).identifier.text) != null) return false;
    for (self.expression_units.items) |name| if (matches(expression, name)) return true;

    return false;
}

fn validateName(self: *Analyzer, name: zx.ast.Name) zx.Error!void {
    if (!@import("binding_path.zig").valid(name.text)) return self.reporter.fail(.name, name.span, "expression bindings require identifier paths");

    for (0..self.symbols.count()) |symbol_index| {
        const symbol = self.symbols.at(symbol_index);

        if (@import("binding_path.zig").overlaps(symbol.name, name.text)) return self.reporter.fail(.name, name.span, "expression binding paths must not overlap");
    }

    for (self.expression_units.items) |unit_name| {
        if (@import("binding_path.zig").overlaps(unit_name, name.text)) return self.reporter.fail(.name, name.span, "expression binding paths must not overlap");
    }
}

pub fn resolveEnumeration(self: *const Analyzer, owner: anytype) ?zx.ir.TypeId {
    const value = syntax.value(owner);
    const root = if (value == .identifier) owner else if (value == .field and syntax.value(value.field.target) == .identifier) value.field.target else return null;
    const name = syntax.value(root).identifier.text;

    for (self.active.items) |id| {
        if (std.mem.eql(u8, self.symbols.at(@backingInt(id)).name, name)) return null;
    }

    if (findConstant(self, name) != null) return null;
    if (lookup(self, root) != null or unit(self, root)) return null;

    if (value == .identifier) {
        if (self.types.resolved.get(name)) |id| return enumeration(self, id);

        for (self.types.aliases) |alias| {
            if (std.mem.eql(u8, alias.name, name)) return enumeration(self, alias.type_id);
        }

        return null;
    }

    if (self.types.aliases.len == 0 or lookup(self, owner) != null or unit(self, owner)) return null;

    for (self.types.aliases) |alias| {
        if (matches(owner, alias.name)) return enumeration(self, alias.type_id);
    }

    return null;
}

fn enumeration(self: *const Analyzer, id: zx.ir.TypeId) ?zx.ir.TypeId {
    return if (self.types.get(id) == .enumeration) id else null;
}

pub fn findConstant(analyzer: *const Analyzer, name: []const u8) ?ir.Constant {
    if (analyzer.constants.len == 0) return null;

    for (analyzer.active.items) |id| {
        if (std.mem.eql(u8, analyzer.symbols.at(@backingInt(id)).name, name)) return null;
    }

    for (analyzer.constants) |constant| {
        if (std.mem.eql(u8, constant.name, name)) return constant;
    }

    return null;
}

pub fn analyzePipeline(self: *Analyzer, expression: anytype, expected: ?ir.TypeId) zx.Error!ir.ExprId {
    const pipe = syntax.value(expression).pipeline;
    const parent = self.pipeline;
    self.pipeline = null;
    defer self.pipeline = parent;

    const input = try self.expression(pipe.input, null);
    const builder = Builder{ .analyzer = self, .span = expression.span };
    const symbol = try builder.symbol("$pipeline_input", self.node(input).type_id);

    if (self.node(input).type_id == @import("types.zig").scalarId(.bool)) try self.refinement.alias(self.allocator, self.nodes.view(), symbol, input);

    self.pipeline = .{ .symbol = symbol, .depth = self.lambda_depth, .owner = self.collection_captures, .scope_start = self.active.items.len };

    const result = try self.expression(pipe.stage, expected);

    if (self.pipeline.?.uses == 0) return self.reporter.fail(.name, pipe.stage.span, "a pipeline stage must reference its input with _");

    const bindings = try self.allocator.alloc(ir.ScopeBinding, 1);

    const borrow = switch (self.node(input).value) {
        .reference, .field, .tuple_field, .index, .optional_value => true,
        else => false,
    };

    bindings[0] = .{ .symbol = symbol, .value = input, .borrow = borrow };

    return builder.expression(self.node(result).type_id, .{ .scope = .{ .bindings = bindings, .result = result } });
}

pub fn probeSymbol(self: *const Analyzer, expression: anytype) ?ir.SymbolId {
    if (unit(self, expression)) return null;
    if (lookup(self, expression)) |binding| return binding;

    const value = syntax.value(expression);

    if (value != .identifier) return null;

    if (std.mem.eql(u8, value.identifier.text, "_")) {
        if (self.pipeline) |pipe| {
            var index = self.active.items.len;

            while (index > pipe.scope_start and index > self.scope_floor) {
                index -= 1;
                const binding = self.active.items[index];

                if (std.mem.eql(u8, self.symbols.at(@backingInt(binding)).name, "_")) return binding;
            }

            if (self.collection_captures == pipe.owner) return if (self.lambda_depth == pipe.depth) pipe.symbol else null;
            if (self.collection_captures) |captures| return captures.cachedSymbol(pipe.owner, pipe.symbol) orelse pipe.symbol;

            return null;
        }
    }

    return self.lookup(value.identifier.text);
}
