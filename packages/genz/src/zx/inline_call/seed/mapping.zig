const std = @import("std");
const ir = @import("zx").ir;
const Unit = @import("../seed.zig");
const Self = @This();
pub const Error = std.mem.Allocator.Error || error{ExpansionLimit};

unit: *Unit,
source: ir.ExpressionTable,
selected: ?[]const bool,
ids: []?ir.ExprId,
symbol_offset: usize,
pub fn init(unit: *Unit, symbols: ir.SymbolTable, expressions: ir.ExpressionTable, selected: ?[]const bool) Error!Self {
    const offset = unit.symbols.count();
    const ids = try unit.allocator.alloc(?ir.ExprId, expressions.count());

    @memset(ids, null);
    for (0..symbols.count()) |index| try unit.symbols.append(unit.allocator, symbols.at(index));

    return .{ .unit = unit, .source = expressions, .selected = selected, .ids = ids, .symbol_offset = offset };
}

pub fn expression(self: *Self, id: ir.ExprId) Error!ir.ExprId {
    if (self.ids[@backingInt(id)]) |mapped| return mapped;
    if (self.unit.depth == 128) return error.ExpansionLimit;

    self.unit.depth += 1;
    defer self.unit.depth -= 1;

    const item = self.source.at(@backingInt(id));
    const selected = if (self.selected) |flags| flags[@backingInt(id)] else true;

    const result = if (selected and item.value == .call and self.unit.plan.accepts(item.value.call.function)) blk: {
        const call = item.value.call;
        const argument = try self.expression(call.argument);
        const function = self.unit.plan.program.functions.at(@backingInt(call.function));
        var child = try init(self.unit, function.symbols, function.expressions, null);
        const returned = try Block.lower(&child, function.body.block(), null, function.output_type, item.span);
        const input: ir.SymbolId = @fromBackingInt(@intCast(child.symbol_offset));

        if (self.unit.costs.items[@backingInt(returned)] > @import("../seed.zig").InlinePlan.limit) return error.ExpansionLimit;

        break :blk try Block.bind(&child, .{ .symbol = input, .value = argument }, returned, item.type_id, item.span);
    } else blk: {
        break :blk try self.unit.append(.{ .type_id = item.type_id, .span = item.span, .value = try self.expressionValue(item.value) });
    };

    self.ids[@backingInt(id)] = result;

    return result;
}

pub fn block(self: *Self, source: ir.Block) Error!ir.BlockId {
    const statements = try self.unit.allocator.alloc(ir.Statement, source.len);

    defer self.unit.allocator.free(statements);

    for (statements, 0..) |*target, index| {
        target.* = switch (source.at(index)) {
            .parallel => |items| .{ .parallel = try self.records(ir.ParallelCall, items) },
            .destructure => |binding| .{ .destructure = .{ .symbols = try self.records(?ir.SymbolId, binding.symbols), .value = try self.expression(binding.value) } },
            .branch => |branch| .{ .branch = .{ .condition = try self.expression(branch.condition), .yes = try self.block(branch.yes), .no = try self.block(branch.no) } },
            .switch_stmt => |selection| blk: {
                const cases = try self.unit.allocator.alloc(ir.SwitchCase, selection.cases.len);

                for (cases, 0..) |*target_case, position| {
                    const case = selection.cases.at(position);
                    target_case.* = .{ .value = try self.mapValue(?ir.ExprId, case.value), .body = try self.block(case.body) };
                }

                break :blk .{ .switch_stmt = .{ .subject = try self.expression(selection.subject), .cases = cases, .exhaustive = selection.exhaustive } };
            },
            inline else => |item, tag| @unionInit(ir.Statement, @tagName(tag), try self.mapValue(@TypeOf(item), item)),
        };
    }

    return self.unit.control.appendBlock(self.unit.allocator, statements);
}

fn expressionValue(self: *Self, source: @FieldType(ir.ExpressionRow, "value")) Error!@FieldType(ir.Expression, "value") {
    return switch (source) {
        .parallel => |items| .{ .parallel = try self.records(ir.ParallelBranch, items) },
        .scope => |item| .{ .scope = .{ .bindings = try self.records(ir.ScopeBinding, item.bindings), .result = try self.expression(item.result) } },
        .match_expr => |item| .{ .match_expr = .{ .subject = try self.mapValue(?ir.ExprId, item.subject), .arms = try self.records(ir.MatchArm, item.arms), .fallback = try self.expression(item.fallback) } },
        .object => |item| .{ .object = .{ .fields = try self.records(ir.ObjectField, item.fields), .evaluation = try self.mapValue([]const ir.ExprId, item.evaluation) } },
        inline else => |item, tag| @unionInit(@FieldType(ir.Expression, "value"), @tagName(tag), try self.mapValue(@TypeOf(item), item)),
    };
}

fn records(self: *Self, comptime Item: type, items: anytype) Error![]const Item {
    const result = try self.unit.allocator.alloc(Item, items.len);

    for (result, 0..) |*mapped, index| mapped.* = try self.mapValue(Item, items.at(index));

    return result;
}

pub fn mapValue(self: *Self, comptime T: type, source: T) Error!T {
    if (T == ir.ExprId) return self.expression(source);
    if (T == ir.SymbolId) return @fromBackingInt(@intCast(self.symbol_offset + @backingInt(source)));

    return switch (@typeInfo(T)) {
        .@"struct" => |info| blk: {
            var result = source;

            inline for (info.field_names) |name| @field(result, name) = try self.mapValue(@FieldType(T, name), @field(source, name));

            break :blk result;
        },
        .@"union" => switch (source) {
            inline else => |payload, tag| @unionInit(T, @tagName(tag), try self.mapValue(@TypeOf(payload), payload)),
        },
        .optional => |info| if (source) |child| try self.mapValue(info.child, child) else null,
        .pointer => |info| blk: {
            if (info.size != .slice or info.child == u8) break :blk source;

            const result = try self.unit.allocator.alloc(info.child, source.len);

            for (source, result) |item, *mapped| mapped.* = try self.mapValue(info.child, item);

            break :blk result;
        },
        else => source,
    };
}

const Block = struct {
    const Span = @import("zx").Span;
    const Mapping = Self;

    pub fn lower(mapping: *Mapping, statements: ir.Block, continuation: ?ir.ExprId, type_id: ir.TypeId, span: Span) Error!ir.ExprId {
        const unit = mapping.unit;

        if (unit.depth == 128) return error.ExpansionLimit;

        unit.depth += 1;
        defer unit.depth -= 1;
        const kind = unit.plan.program.typeOf(type_id);
        var result = continuation;

        if (result == null and kind == .scalar and kind.scalar == .void) result = try unit.append(.{ .type_id = type_id, .span = span, .value = .unit });

        var index = statements.len;

        while (index != 0) {
            index -= 1;

            switch (statements.at(index)) {
                .result => |value| result = if (value) |id| try mapping.expression(id) else try unit.append(.{ .type_id = type_id, .span = span, .value = .unit }),
                .constant => |binding| result = try bind(mapping, try mapping.mapValue(ir.ScopeBinding, .{ .symbol = binding.symbol, .value = binding.value }), result.?, type_id, span),
                .evaluate => |value| result = try bind(mapping, .{ .symbol = null, .value = try mapping.expression(value) }, result.?, type_id, span),
                .destructure => |binding| {
                    const value = try mapping.expression(binding.value);
                    const tuple_type = mapping.source.at(@backingInt(binding.value)).type_id;
                    const tuple = unit.plan.program.typeOf(tuple_type).tuple;
                    const symbol = try unit.symbol(.{ .name = "inline_tuple", .type_id = tuple_type, .span = span });
                    const reference = try unit.append(.{ .type_id = tuple_type, .span = span, .value = .{ .reference = symbol } });
                    var position = binding.symbols.len;

                    while (position != 0) {
                        position -= 1;
                        const target = binding.symbols.at(position) orelse continue;
                        const field = try unit.append(.{ .type_id = tuple.at(position), .span = span, .value = .{ .tuple_field = .{ .target = reference, .index = @intCast(position) } } });

                        result = try bind(mapping, .{ .symbol = try mapping.mapValue(ir.SymbolId, target), .value = field }, result.?, type_id, span);
                    }

                    result = try bind(mapping, .{ .symbol = symbol, .value = value }, result.?, type_id, span);
                },
                .branch => |branch| {
                    const condition = try mapping.expression(branch.condition);
                    const continuing = !returns(branch.yes) and !returns(branch.no);
                    const branch_type = if (continuing) scalarType(unit.plan.program, .void) else type_id;
                    const tail = if (continuing) null else result;
                    const yes = try lower(mapping, branch.yes, tail, branch_type, span);
                    const no = try lower(mapping, branch.no, tail, branch_type, span);
                    const value = try unit.append(.{ .type_id = branch_type, .span = span, .value = .{ .conditional = .{ .condition = condition, .yes = yes, .no = no } } });

                    result = if (continuing) try bind(mapping, .{ .symbol = null, .value = value }, result.?, type_id, span) else value;
                },
                .switch_stmt => |selection| {
                    const continuing = for (0..selection.cases.len) |case_index| {
                        const case = selection.cases.at(case_index);

                        if (returns(case.body)) break false;
                    } else true;

                    const value = try select(mapping, selection, if (continuing) null else result, if (continuing) scalarType(unit.plan.program, .void) else type_id, span);

                    result = if (continuing) try bind(mapping, .{ .symbol = null, .value = value }, result.?, type_id, span) else value;
                },
                .parallel, .store_set => unreachable,
            }
        }

        if (result) |value| return value;

        std.debug.assert(unit.plan.program.typeOf(type_id) == .scalar and unit.plan.program.typeOf(type_id).scalar == .void);

        return unit.append(.{ .type_id = type_id, .span = span, .value = .unit });
    }
    pub fn bind(mapping: *Mapping, binding: ir.ScopeBinding, result: ir.ExprId, type_id: ir.TypeId, span: Span) Error!ir.ExprId {
        const unit = mapping.unit;
        const value = unit.expressions.view().at(@backingInt(result)).value;
        const previous_count = if (value == .scope) value.scope.bindings.len else 0;
        const bindings = try unit.allocator.alloc(ir.ScopeBinding, previous_count + 1);

        bindings[0] = binding;

        for (0..previous_count) |index| bindings[index + 1] = value.scope.bindings.at(index);

        return unit.append(.{ .type_id = type_id, .span = span, .value = .{ .scope = .{
            .bindings = bindings,
            .result = if (value == .scope) value.scope.result else result,
        } } });
    }

    fn select(mapping: *Mapping, selection: @FieldType(ir.StatementRow, "switch_stmt"), continuation: ?ir.ExprId, type_id: ir.TypeId, span: Span) Error!ir.ExprId {
        const unit = mapping.unit;
        const subject = try mapping.expression(selection.subject);
        const subject_type = mapping.source.at(@backingInt(selection.subject)).type_id;
        const symbol = try unit.symbol(.{ .name = "inline_subject", .type_id = subject_type, .span = span });
        const reference = try unit.append(.{ .type_id = subject_type, .span = span, .value = .{ .reference = symbol } });
        var fallback = continuation;
        var arms: std.ArrayList(ir.MatchArm) = .empty;

        for (0..selection.cases.len) |case_index| {
            const case = selection.cases.at(case_index);

            if (case.value == null) {
                fallback = try lower(mapping, case.body, continuation, type_id, span);
            }
        }

        for (0..selection.cases.len) |index| {
            const case = selection.cases.at(index);
            const value = case.value orelse continue;
            const body = try lower(mapping, case.body, continuation, type_id, span);

            if (fallback == null and selection.exhaustive and index + 1 == selection.cases.len) {
                fallback = body;

                continue;
            }

            try arms.append(unit.allocator, .{ .condition = try mapping.expression(value), .result = body });
        }

        const last = fallback orelse try lower(mapping, (ir.ControlBody{}).block(), null, type_id, span);
        const result = try unit.append(.{ .type_id = type_id, .span = span, .value = .{ .match_expr = .{ .subject = reference, .arms = try arms.toOwnedSlice(unit.allocator), .fallback = last } } });

        return bind(mapping, .{ .symbol = symbol, .value = subject }, result, type_id, span);
    }
    fn scalarType(program: ir.Program, kind: ir.Scalar) ir.TypeId {
        for (0..program.types.count()) |index| {
            const value = program.types.at(index);

            if (value == .scalar and value.scalar == kind) return @fromBackingInt(@intCast(index));
        }

        unreachable;
    }

    fn returns(statements: ir.Block) bool {
        for (0..statements.len) |statement_index| {
            const statement = statements.at(statement_index);

            switch (statement) {
                .result => return true,
                .branch => |branch| if (returns(branch.yes) or returns(branch.no)) return true,
                .switch_stmt => |selection| for (0..selection.cases.len) |case_index| {
                    const case = selection.cases.at(case_index);

                    if (returns(case.body)) return true;
                },
                else => {},
            }
        }

        return false;
    }
};
