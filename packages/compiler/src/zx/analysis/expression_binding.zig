const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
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

    if (@import("constants/lookup.zig").find(self, name) != null) return null;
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
