const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const syntax = zx.syntax.borrow;
const Analyzer = @import("analyzer.zig");

pub fn reference(self: *Analyzer, symbol: ir.SymbolId, span: zx.Span) zx.Error!ir.ExprId {
    const original = self.symbols.at(@backingInt(symbol)).type_id;
    const value = try self.append(.{ .span = span, .type_id = original, .value = .{ .reference = symbol } });
    const refined = typeOf(self, symbol);

    return if (refined == original) value else self.append(.{ .span = span, .type_id = refined, .value = .{ .optional_value = value } });
}

pub fn typeOf(self: *const Analyzer, symbol: ir.SymbolId) ir.TypeId {
    const id = self.symbols.at(@backingInt(symbol)).type_id;

    return self.refinement.typeOf(self.types.items.view(), id, symbol);
}

pub fn project(self: *Analyzer, id: ir.ExprId) zx.Error!ir.ExprId {
    const expression = self.node(id);
    const target = self.types.get(expression.type_id);

    if (target != .optional or !self.refinement.containsValue(self.nodes.view(), id)) return id;

    return self.append(.{ .span = expression.span, .type_id = target.optional, .value = .{ .optional_value = id } });
}

pub fn containsField(self: *const Analyzer, expression: anytype) bool {
    for (0..self.refinement.projectionCount()) |index| {
        const projection = self.refinement.projectionAt(index) orelse continue;

        if (matches(self, expression, projection)) return true;
    }

    return false;
}

fn matches(self: *const Analyzer, expression: anytype, projection: ir.ExprId) bool {
    var source = expression;
    var value = projection;
    var remaining = self.nodes.view().count();

    while (remaining != 0) : (remaining -= 1) {
        const node = self.node(value).value;

        switch (node) {
            .optional_value => |child| value = child,
            .reference => |symbol| {
                const binding = @import("expression_binding.zig").probeSymbol(self, source) orelse return false;

                return binding == symbol;
            },
            .field => |field| {
                const source_value = syntax.value(source);

                if (source_value != .field) return false;

                const target = self.types.get(self.node(field.target).type_id);

                if (target != .object or field.index >= target.object.len) return false;
                if (!std.mem.eql(u8, target.object.at(field.index).name, source_value.field.name.text)) return false;

                source = source_value.field.target;
                value = field.target;
            },
            else => return false,
        }
    }

    return false;
}

pub fn addFact(analyzer: *Analyzer, options: @import("expression.zig").Options, name: []const u8, span: zx.Span) zx.Error!void {
    var selected: ?zx.ir.SymbolId = null;
    var prefix: usize = 0;

    for (analyzer.expression_bindings.items, 0..) |symbol, index| {
        const binding = options.bindingAt(index);
        const length = binding.name.len;

        if (length < prefix or length > name.len or !std.mem.startsWith(u8, name, binding.name)) continue;
        if (length != name.len and name[length] != '.') continue;

        selected = symbol;
        prefix = length;
    }

    const symbol = selected orelse return analyzer.reporter.fail(.contract, span, "branch fact requires a visible binding");

    if (prefix == name.len) return analyzer.refinement.add(analyzer.allocator, symbol);

    var value = try reference(analyzer, symbol, span);
    var parts = std.mem.splitScalar(u8, name[prefix + 1 ..], '.');

    while (parts.next()) |part| {
        const target = analyzer.types.get(analyzer.node(value).type_id);

        if (target != .object) return analyzer.reporter.fail(.contract, span, "branch fact requires a valid field path");

        for (0..target.object.len) |index| {
            const field = target.object.at(index);

            if (!std.mem.eql(u8, field.name, part)) continue;

            const projection = try analyzer.append(.{
                .span = span,
                .type_id = field.type_id,
                .value = .{ .field = .{ .target = value, .index = @intCast(index) } },
            });

            value = try project(analyzer, projection);

            break;
        } else return analyzer.reporter.fail(.contract, span, "branch fact requires a valid field path");
    }

    try analyzer.refinement.addValue(analyzer.allocator, analyzer.nodes.view(), value);
}
