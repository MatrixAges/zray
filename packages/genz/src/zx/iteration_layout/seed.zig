const std = @import("std");
const ir = @import("zx").ir;
const layout = @import("types_seed.zig");
const aggregate = layout.aggregate;
const supported = layout.supported;
const represented = layout.represented;

pub fn shallow(allocator: std.mem.Allocator, program: ir.Program, iteration: ir.Iteration) std.mem.Allocator.Error!bool {
    const root = program.expression(iteration.initial).type_id;

    if (!aggregate(program, root) or !fresh(program, iteration.body)) return false;

    const functions = try allocator.alloc(bool, program.functions.count());

    defer allocator.free(functions);

    for (functions, 0..) |*safe, index| {
        const function = program.functions.at(index);

        safe.* = !contains(program, function.input_type, root) and !contains(program, function.output_type, root);
    }

    return analyze(allocator, program, &.{ iteration.condition, iteration.body }, functions, false, root);
}

pub fn analyze(allocator: std.mem.Allocator, program: ir.Program, roots: []const ir.ExprId, functions: []const bool, deep_layout: bool, root: ?ir.TypeId) std.mem.Allocator.Error!bool {
    const safe = try allocator.alloc(bool, program.expressions.count());

    defer allocator.free(safe);

    for (0..program.expressions.count()) |index| {
        const expression = program.expressions.at(index);

        if (deep_layout and (!supported(program, expression.type_id) or !deepOperation(program, expression))) {
            safe[index] = false;

            continue;
        }

        if (root) |root_type| if (observes(program, expression, root_type)) {
            safe[index] = false;

            continue;
        };

        safe[index] = switch (expression.value) {
            .integer, .negative_integer, .float, .string, .boolean, .none, .unit, .enum_value, .error_value, .reference => true,
            .store_get, .capture, .task, .await_task, .cancel_task, .parallel => false,
            .some, .optional_value, .length => |child| safe[@backingInt(child)],
            .field, .tuple_field => |field| safe[@backingInt(field.target)],
            .index => |item| safe[@backingInt(item.target)] and safe[@backingInt(item.index)],
            .list, .tuple, .template => |items| all(safe, items),
            .list_operation => |item| safe[@backingInt(item.target)] and all(safe, item.arguments),
            .list_update => |item| safe[@backingInt(item.target)] and safe[@backingInt(item.index)] and safe[@backingInt(item.value)],
            .call => |item| @backingInt(item.function) < functions.len and functions[@backingInt(item.function)] and safe[@backingInt(item.argument)],
            .unary => |item| safe[@backingInt(item.operand)],
            .binary => |item| safe[@backingInt(item.left)] and safe[@backingInt(item.right)],
            .conditional => |item| safe[@backingInt(item.condition)] and safe[@backingInt(item.yes)] and safe[@backingInt(item.no)],
            .transform => |item| safe[@backingInt(item.target)] and safe[@backingInt(item.body)] and (if (item.initial) |initial| safe[@backingInt(initial)] else true),
            .iteration => |item| safe[@backingInt(item.initial)] and safe[@backingInt(item.condition)] and safe[@backingInt(item.body)],
            .scope => |scope| scope_block: {
                for (0..scope.bindings.len) |record_index| {
                    const binding = scope.bindings.at(record_index);

                    if (!safe[@backingInt(binding.value)]) break :scope_block false;
                }

                break :scope_block safe[@backingInt(scope.result)];
            },
            .match_expr => |selection| match_block: {
                if (selection.subject) |subject| if (!safe[@backingInt(subject)]) break :match_block false;

                for (0..selection.arms.len) |record_index| {
                    const arm = selection.arms.at(record_index);

                    if (!safe[@backingInt(arm.condition)] or !safe[@backingInt(arm.result)]) break :match_block false;
                }

                break :match_block safe[@backingInt(selection.fallback)];
            },
            .object => |object| object_block: {
                if (!all(safe, object.evaluation)) break :object_block false;

                for (0..object.fields.len) |record_index| {
                    const field = object.fields.at(record_index);

                    if (!safe[@backingInt(field.value)]) break :object_block false;
                }

                break :object_block true;
            },
        };
    }

    return all(safe, roots);
}

fn deepOperation(program: ir.Program, expression: ir.ExpressionRow) bool {
    return switch (expression.value) {
        .transform, .iteration => false,
        .list => !represented(program, program.typeOf(expression.type_id).list),
        .list_update => |update| !represented(program, program.expression(update.value).type_id),
        .list_operation => |operation| operation.kind != .slice and !represented(program, program.typeOf(program.expression(operation.target).type_id).list),
        .call => |call| blk: {
            const function = program.functions.at(@backingInt(call.function));

            break :blk !listEscape(program, function.input_type, function.output_type);
        },
        .binary => |binary| binary.operator == .coalesce or
            ((binary.operator == .equal or binary.operator == .not_equal) and (program.expression(binary.left).value == .none or program.expression(binary.right).value == .none)) or
            (!represented(program, program.expression(binary.left).type_id) and !represented(program, program.expression(binary.right).type_id)),
        .match_expr => |selection| if (selection.subject) |subject| !represented(program, program.expression(subject).type_id) else true,
        else => true,
    };
}

fn all(safe: []const bool, items: []const ir.ExprId) bool {
    for (items) |item| if (!safe[@backingInt(item)]) return false;

    return true;
}

fn listEscape(program: ir.Program, input: ir.TypeId, output: ir.TypeId) bool {
    return switch (program.typeOf(output)) {
        .list => |child| borrowedProduct(program, input, child),
        .optional => |child| listEscape(program, input, child),
        .object => |fields| blk: {
            for (0..fields.len) |index| if (listEscape(program, input, fields.at(index).type_id)) break :blk true;

            break :blk false;
        },
        .tuple => |items| blk: {
            for (0..items.len) |index| if (listEscape(program, input, items.at(index))) break :blk true;

            break :blk false;
        },
        else => false,
    };
}

fn borrowedProduct(program: ir.Program, input: ir.TypeId, output: ir.TypeId) bool {
    const kind = program.typeOf(input);

    if ((kind == .object or kind == .tuple) and (input == output or @import("../value_call/analysis.zig").containsDescendant(program, output, input))) return true;

    return switch (kind) {
        .optional => |child| borrowedProduct(program, child, output),
        .object => |fields| blk: {
            for (0..fields.len) |index| if (borrowedProduct(program, fields.at(index).type_id, output)) break :blk true;

            break :blk false;
        },
        .tuple => |items| blk: {
            for (0..items.len) |index| if (borrowedProduct(program, items.at(index), output)) break :blk true;

            break :blk false;
        },
        else => false,
    };
}

fn contains(program: ir.Program, type_id: ir.TypeId, root: ir.TypeId) bool {
    return type_id == root or @import("../value_call/analysis.zig").containsDescendant(program, type_id, root);
}

fn observes(program: ir.Program, expression: ir.ExpressionRow, root: ir.TypeId) bool {
    return switch (expression.value) {
        .binary => |binary| (binary.operator == .equal or binary.operator == .not_equal) and
            (contains(program, program.expression(binary.left).type_id, root) or contains(program, program.expression(binary.right).type_id, root)),
        .match_expr => |selection| if (selection.subject) |subject| contains(program, program.expression(subject).type_id, root) else false,
        else => false,
    };
}

fn fresh(program: ir.Program, id: ir.ExprId) bool {
    return switch (program.expression(id).value) {
        .object, .tuple => true,
        .scope => |scope| blk: {
            if (scope.bindings.len != 0) {
                const last = scope.bindings.at(scope.bindings.len - 1);
                const result = program.expression(scope.result).value;

                if (result == .reference and last.symbol == result.reference) break :blk fresh(program, last.value);
            }

            break :blk fresh(program, scope.result);
        },
        .conditional => |selection| fresh(program, selection.yes) and fresh(program, selection.no),
        .match_expr => |selection| blk: {
            for (0..selection.arms.len) |index| if (!fresh(program, selection.arms.at(index).result)) break :blk false;

            break :blk fresh(program, selection.fallback);
        },
        else => false,
    };
}

pub const Identity = struct {
    /// The pure `functions` that compare no represented aggregates by identity, themselves or through their callees; a
    /// fact of the whole program, computed once. A function may only rely on functions before it, so every body is
    /// checked on its own on all cores, keeping the functions it calls, and a pass in order then joins the callees.
    pub fn functions(allocator: std.mem.Allocator, program: ir.Program, pure: []const bool) std.mem.Allocator.Error![]bool {
        const Checking = struct {
            program: ir.Program,
            pure: []const bool,
            local: []bool,
            callees: [][]const u32,
            arenas: []std.heap.ArenaAllocator,
            next: std.atomic.Value(usize) = .init(0),
            failed: std.atomic.Value(bool) = .init(false),
            fn run(work: *@This(), participant: usize) void {
                const arena = work.arenas[participant].allocator();
                var found: std.ArrayList(u32) = .empty;

                while (!work.failed.load(.monotonic)) {
                    const index = work.next.fetchAdd(1, .monotonic);

                    if (index >= work.local.len) return;

                    work.callees[index] = &.{};
                    work.local[index] = false;

                    if (!work.pure[index]) continue;

                    const function = work.program.functions.at(index);

                    found.clearRetainingCapacity();

                    work.local[index] = body(arena, work.program, function.expressions, function.contracts, index, &found) catch return work.failed.store(true, .monotonic);
                    work.callees[index] = arena.dupe(u32, found.items) catch return work.failed.store(true, .monotonic);
                }
            }
        };

        const count = program.functions.count();
        const arenas = try allocator.alloc(std.heap.ArenaAllocator, @import("zx").parallel.width());

        defer allocator.free(arenas);

        for (arenas) |*arena| arena.* = .init(std.heap.smp_allocator);

        defer for (arenas) |*arena| arena.deinit();

        const safe = try allocator.alloc(bool, count);
        var work = Checking{ .program = program, .pure = pure, .local = safe, .callees = try allocator.alloc([]const u32, count), .arenas = arenas };

        defer allocator.free(work.callees);

        @import("zx").parallel.spread(Checking, &work, Checking.run, @min(arenas.len, count));

        if (work.failed.load(.monotonic)) return error.OutOfMemory;

        for (safe, work.callees) |*value, called| {
            if (value.*) value.* = for (called) |callee| {
                if (!safe[callee]) break false;
            } else true;
        }

        return safe;
    }

    /// Whether a body compares no represented aggregates by identity, keeping the functions it calls in `callees`; false
    /// once it calls a function from `limit` on, which has not been decided before it.
    fn body(allocator: std.mem.Allocator, program: ir.Program, expressions: ir.ExpressionTable, contracts: ir.ContractTable, limit: usize, callees: *std.ArrayList(u32)) std.mem.Allocator.Error!bool {
        for (0..expressions.count()) |index| switch (expressions.at(index).value) {
            .call => |call| {
                const callee = @backingInt(call.function);

                if (callee > limit) return false;
                if (callee == limit) continue;
                try callees.append(allocator, @intCast(callee));
            },
            .binary => |binary| {
                if (binary.operator != .equal and binary.operator != .not_equal) continue;

                const left = expressions.at(@backingInt(binary.left));
                const right = expressions.at(@backingInt(binary.right));

                if (left.value != .none and right.value != .none and (represented(program, left.type_id) or represented(program, right.type_id))) return false;
            },
            else => {},
        };

        for (contracts.expressions) |table| if (!try body(allocator, program, table.*, .{}, limit, callees)) return false;

        return true;
    }
};
