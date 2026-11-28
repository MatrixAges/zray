const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
const ir = zx.ir;
const Analyzer = @import("../analyzer.zig");
const Types = @import("../types.zig");
const statements = @import("../analyzer.zig").Statements;
const Self = @This();

analyzer: *Analyzer,
state: ir.SymbolId,
scope_start: usize,
bindings: std.ArrayList(ir.ScopeBinding) = .empty,
pub fn analyze(analyzer: *Analyzer, source: anytype, parameter: ir.SymbolId) zx.Error!ir.ExprId {
    const start = analyzer.active.items.len;
    const facts = analyzer.refinement.mark();

    defer analyzer.active.shrinkRetainingCapacity(start);
    defer analyzer.refinement.restore(facts);

    var self = Self{ .analyzer = analyzer, .state = parameter, .scope_start = start };

    for (0..source.statements.len) |index| try self.statement(syntax.item(source.statements, index));

    const result = try self.reference(self.state, source.span);

    return analyzer.append(.{ .span = source.span, .type_id = analyzer.node(result).type_id, .value = .{ .scope = .{
        .bindings = try self.bindings.toOwnedSlice(analyzer.allocator),
        .result = result,
    } } });
}

pub fn analyzeValue(analyzer: *Analyzer, source: anytype, expected: ?ir.TypeId) zx.Error!ir.ExprId {
    const start = analyzer.active.items.len;
    const facts = analyzer.refinement.mark();

    defer analyzer.active.shrinkRetainingCapacity(start);
    defer analyzer.refinement.restore(facts);

    var self = Self{ .analyzer = analyzer, .state = @fromBackingInt(0), .scope_start = analyzer.scope_floor };

    for (0..source.statements.len) |index| {
        const item = syntax.item(source.statements, index);

        if (item.value == .result) {
            if (index + 1 != source.statements.len or item.value.result == null) return analyzer.reporter.fail(.return_path, item.span, "callback blocks require a final return value");

            const result = try analyzer.expression(item.value.result.?, expected);

            return analyzer.append(.{ .span = source.span, .type_id = analyzer.node(result).type_id, .value = .{ .scope = .{
                .bindings = try self.bindings.toOwnedSlice(analyzer.allocator),
                .result = result,
            } } });
        }

        switch (item.value) {
            .constant, .destructure, .evaluate => try self.statement(item),
            else => return analyzer.reporter.fail(.unsupported, item.span, "value callback blocks support local bindings and a final return"),
        }
    }

    return analyzer.reporter.fail(.return_path, source.span, "callback blocks require a final return value");
}

fn statement(self: *Self, source: anytype) zx.Error!void {
    const analyzer = self.analyzer;

    switch (source.value) {
        .evaluate => |value| try self.bindings.append(analyzer.allocator, .{ .symbol = null, .value = try @import("../analyzer.zig").Statements.evaluate(analyzer, value) }),
        .constant => |binding| {
            try self.bindingName(binding.name);

            const annotation = if (binding.annotation) |value| try analyzer.resolveType(value) else null;
            const value = try analyzer.expression(binding.value, annotation);
            _ = try self.bind(binding.name, value, self.scope_start);
        },
        .destructure => |binding| {
            const value = try analyzer.expression(binding.value, null);
            const target = analyzer.types.get(analyzer.node(value).type_id);

            if (binding.pattern) |pattern| {
                const patterns = @import("../analyzer.zig").BindingPattern;
                const is_flat = patterns.flat(pattern);

                if (analyzer.node(value).value == .capture and !is_flat) return analyzer.reporter.fail(.type_mismatch, source.span, "try destructuring requires a flat complete tuple binding");
                if (analyzer.node(value).value != .capture and !(is_flat and target == .tuple and binding.names.len <= target.tuple.len)) return patterns.scope(self, pattern, value);
            }

            const strict = analyzer.node(value).value == .capture or binding.pattern == null;

            if (target != .tuple or (strict and target.tuple.len != binding.names.len)) return analyzer.reporter.fail(.type_mismatch, source.span, "tuple destructuring must match every result slot");

            const saved = try self.temporary(value);
            const symbols = try analyzer.allocator.alloc(?ir.SymbolId, target.tuple.len);

            @memset(symbols, null);

            for (0..binding.names.len, 0..) |view_index, index| {
                const type_id = target.tuple.at(view_index);
                const name = syntax.item(binding.names, index);

                if (std.mem.eql(u8, name.text, "_")) continue;
                try self.bindingName(name);

                const item = try analyzer.append(.{ .span = name.span, .type_id = type_id, .value = .{ .tuple_field = .{ .target = saved, .index = @intCast(index) } } });
                symbols[index] = try self.bind(name, item, self.scope_start);
            }

            try analyzer.refinement.bind(analyzer.allocator, analyzer.nodes.view(), value, symbols);
        },
        .state_update => |update| {
            const location = try analyzer.expression(update.target, null);

            if (update.operator == null and analyzer.node(location).value == .reference and analyzer.node(location).value.reference == self.state) {
                const value = try analyzer.expression(update.value, analyzer.node(location).type_id);

                try self.advance(value, source.span);

                return;
            }

            const place = try prepareUpdate(self, location, update.operator != null);
            const target = place.value;
            const type_id = analyzer.node(target).type_id;
            var value = try analyzer.expression(update.value, type_id);

            if (update.operator) |operator| {
                if (!Types.isInteger(type_id) and !Types.isFloat(type_id)) return analyzer.reporter.fail(.type_mismatch, source.span, "compound updates require numeric state values");

                value = try analyzer.append(.{ .span = source.span, .type_id = type_id, .value = .{ .binary = .{ .operator = operator, .left = target, .right = value } } });
            }

            try self.advance(try replaceUpdate(analyzer, place, value), source.span);
        },
        .branch => |branch| {
            const condition = try analyzer.expression(branch.condition, Types.scalarId(.bool));
            const facts = analyzer.refinement.mark();

            try analyzer.refinement.assume(analyzer.allocator, analyzer.nodes.view(), condition, true);

            const yes = try analyze(analyzer, branch.yes, self.state);

            analyzer.refinement.restore(facts);

            try analyzer.refinement.assume(analyzer.allocator, analyzer.nodes.view(), condition, false);

            const no = if (branch.no) |body| try analyze(analyzer, body, self.state) else try self.reference(self.state, source.span);

            analyzer.refinement.restore(facts);

            const value = try analyzer.append(.{ .span = source.span, .type_id = analyzer.node(yes).type_id, .value = .{ .conditional = .{ .condition = condition, .yes = yes, .no = no } } });

            try self.advance(value, source.span);
        },
        .switch_stmt => |switch_value| try self.switchStatement(switch_value, source.span),
        .result => return analyzer.reporter.fail(.return_path, source.span, "loop steps yield state at the block end; return is not allowed"),
        .store_set => return analyzer.reporter.fail(.capability, source.span, "Store writes are not allowed in loop callbacks"),
    }
}

fn switchStatement(self: *Self, source: anytype, span: zx.Span) zx.Error!void {
    const analyzer = self.analyzer;
    const subject = try analyzer.expression(source.subject, null);
    const type_id = analyzer.node(subject).type_id;
    const target = analyzer.types.get(type_id);

    if (!statements.isSwitchSubject(type_id, target)) return analyzer.reporter.fail(.type_mismatch, source.subject.span, "switch requires an enum, finite error, integer, bool or string");

    var arms: std.ArrayList(ir.MatchArm) = .empty;
    var fallback: ?ir.ExprId = null;

    for (0..source.cases.len) |index| {
        const case = syntax.item(source.cases, index);

        if (case.value) |label_source| {
            const label = try analyzer.expression(label_source, type_id);

            if (!statements.isCaseConstant(analyzer.node(label).value)) return analyzer.reporter.fail(.type_mismatch, label_source.span, "case labels must be literals, enum members or finite errors");
            for (arms.items) |arm| if (statements.equalCaseConstants(analyzer.node(arm.condition).value, analyzer.node(label).value)) return analyzer.reporter.fail(.name, label_source.span, "duplicate switch case");
            try arms.append(analyzer.allocator, .{ .condition = label, .result = try analyze(analyzer, case.body, self.state) });
        } else {
            if (fallback != null) return analyzer.reporter.fail(.name, case.span, "duplicate switch default");

            fallback = try analyze(analyzer, case.body, self.state);
        }
    }

    const result = try analyzer.append(.{ .span = span, .type_id = analyzer.symbols.at(@backingInt(self.state)).type_id, .value = .{ .match_expr = .{
        .subject = subject,
        .arms = try arms.toOwnedSlice(analyzer.allocator),
        .fallback = fallback orelse try self.reference(self.state, span),
    } } });

    try self.advance(result, span);
}

pub fn bindingName(self: *Self, name: zx.ast.Name) zx.Error!void {
    try @import("../analyzer.zig").Statements.bindingName(self.analyzer, name);
    if (std.mem.eql(u8, name.text, self.analyzer.symbols.at(@backingInt(self.state)).name)) return self.analyzer.reporter.fail(.name, name.span, "the loop state parameter cannot be redeclared");
}

pub fn bind(self: *Self, name: zx.ast.Name, value: ir.ExprId, scope_start: usize) zx.Error!ir.SymbolId {
    const analyzer = self.analyzer;
    const type_id = analyzer.node(value).type_id;

    if (type_id == Types.scalarId(.void)) return analyzer.reporter.fail(.type_mismatch, name.span, "void results cannot be bound to a value");

    const symbol = try analyzer.bind(name, type_id, scope_start);

    const borrow = switch (analyzer.node(value).value) {
        .reference, .field, .tuple_field, .index, .optional_value => true,
        else => false,
    };

    if (type_id == Types.scalarId(.bool)) try analyzer.refinement.alias(analyzer.allocator, analyzer.nodes.view(), symbol, value);
    try self.bindings.append(analyzer.allocator, .{ .symbol = symbol, .value = value, .borrow = borrow });

    return symbol;
}

fn reference(self: *Self, symbol: ir.SymbolId, span: zx.Span) zx.Error!ir.ExprId {
    return self.analyzer.append(.{ .span = span, .type_id = self.analyzer.symbols.at(@backingInt(symbol)).type_id, .value = .{ .reference = symbol } });
}

pub fn temporary(self: *Self, value: ir.ExprId) zx.Error!ir.ExprId {
    const span = self.analyzer.node(value).span;
    const symbol = try self.bind(.{ .text = "iteration_value", .span = span }, value, self.analyzer.active.items.len);

    _ = self.analyzer.active.pop();

    return self.reference(symbol, span);
}

fn advance(self: *Self, value: ir.ExprId, span: zx.Span) zx.Error!void {
    const name = self.analyzer.symbols.at(@backingInt(self.state)).name;

    self.state = try self.bind(.{ .text = name, .span = span }, value, self.analyzer.active.items.len);
}

const Place = struct {
    value: ir.ExprId,
    parent: ?*const Place,
    projection: union(enum) { root, field: u32, tuple_field: u32, index: ir.ExprId },
};

fn prepareUpdate(loop_block: *Self, target: ir.ExprId, read_value: bool) zx.Error!*const Place {
    const analyzer = loop_block.analyzer;
    const source = analyzer.node(target);
    var place: Place = undefined;

    switch (source.value) {
        .reference => |symbol| {
            if (symbol != loop_block.state) return analyzer.reporter.fail(.ownership, source.span, "only the loop state parameter can be updated");

            place = .{ .value = target, .parent = null, .projection = .root };
        },
        .field, .tuple_field => |field| {
            const parent = try prepareUpdate(loop_block, field.target, analyzer.node(field.target).value == .index);
            const projected = ir.Projection{ .target = parent.value, .index = field.index };
            const value = try analyzer.append(.{ .span = source.span, .type_id = source.type_id, .value = if (source.value == .field) .{ .field = projected } else .{ .tuple_field = projected } });

            place = .{ .value = value, .parent = parent, .projection = if (source.value == .field) .{ .field = field.index } else .{ .tuple_field = field.index } };
        },
        .index => |item| {
            if (analyzer.types.get(analyzer.node(item.target).type_id) != .list) return analyzer.reporter.fail(.ownership, source.span, "string bytes are immutable");

            const parent = try prepareUpdate(loop_block, item.target, true);
            const index = try loop_block.temporary(item.index);
            const value = try analyzer.append(.{ .span = source.span, .type_id = source.type_id, .value = .{ .index = .{ .target = parent.value, .index = index } } });

            place = .{ .value = value, .parent = parent, .projection = .{ .index = index } };
        },
        else => return analyzer.reporter.fail(.ownership, source.span, "state updates require a field, index or the state parameter"),
    }

    if (read_value) place.value = try loop_block.temporary(place.value);

    const result = try analyzer.allocator.create(Place);

    result.* = place;

    return result;
}

fn replaceUpdate(self: *Analyzer, place: *const Place, value: ir.ExprId) zx.Error!ir.ExprId {
    const parent = place.parent orelse return value;
    const container = self.node(parent.value);

    const replacement = switch (place.projection) {
        .root => unreachable,
        .index => |index| try self.append(.{ .span = container.span, .type_id = container.type_id, .value = .{ .list_update = .{ .target = parent.value, .index = index, .value = value } } }),
        .field => |selected| result: {
            const fields = self.types.get(container.type_id).object;
            const updated = try self.allocator.alloc(ir.ObjectField, fields.len);

            for (updated, 0..) |*entry, index| entry.* = .{
                .index = @intCast(index),
                .value = if (index == selected) value else try self.append(.{
                    .span = container.span,
                    .type_id = fields.at(index).type_id,
                    .value = .{ .field = .{ .target = parent.value, .index = @intCast(index) } },
                }),
            };

            break :result try self.append(.{ .span = container.span, .type_id = container.type_id, .value = .{ .object = .{ .fields = updated, .evaluation = &.{} } } });
        },
        .tuple_field => |selected| result: {
            const elements = self.types.get(container.type_id).tuple;
            const updated = try self.allocator.alloc(ir.ExprId, elements.len);

            for (updated, 0..) |*entry, index| entry.* = if (index == selected) value else try self.append(.{
                .span = container.span,
                .type_id = elements.at(index),
                .value = .{ .tuple_field = .{ .target = parent.value, .index = @intCast(index) } },
            });

            break :result try self.append(.{ .span = container.span, .type_id = container.type_id, .value = .{ .tuple = updated } });
        },
    };

    return replaceUpdate(self, parent, replacement);
}
