const std = @import("std");
const ir = @import("zx").ir;
const Plan = @import("../seed.zig").InlinePlan;
const Self = @This();
const Error = std.mem.Allocator.Error;

allocator: std.mem.Allocator,
program: ir.Program,
marked: []bool,
seen: []bool,
pub fn create(allocator: std.mem.Allocator, expressions: ir.ExpressionTable, body: ir.ControlBody, plan: Plan) Error!?[]bool {
    const marked = try allocator.alloc(bool, expressions.count());
    const seen = try allocator.alloc(bool, expressions.count());
    var program = plan.program;
    program.expressions = expressions;

    var self = Self{ .allocator = allocator, .program = program, .marked = marked, .seen = seen };

    @memset(marked, false);
    @memset(seen, false);

    try self.statements(body.block());

    var cost: usize = 0;

    for (0..expressions.count(), marked) |expression_index, selected| {
        if (!selected) continue;
        if (expressions.callee(expression_index)) |function| cost +|= plan.costs[@backingInt(function)];
    }

    return if (cost != 0 and cost <= Plan.limit) marked else null;
}

/// The selection of every function of `program`, or null for one that keeps its calls; functions select
/// independently, so all cores share the work, each participant allocating from its own of `arenas`.
pub fn functions(allocator: std.mem.Allocator, arenas: []std.heap.ArenaAllocator, program: ir.Program, plan: Plan) Error![]?[]bool {
    const Selecting = struct {
        program: ir.Program,
        plan: Plan,
        arenas: []std.heap.ArenaAllocator,
        selections: []?[]bool,
        next: std.atomic.Value(usize) = .init(0),
        failed: std.atomic.Value(bool) = .init(false),
        fn run(work: *@This(), participant: usize) void {
            const arena = work.arenas[participant].allocator();

            while (!work.failed.load(.monotonic)) {
                const index = work.next.fetchAdd(1, .monotonic);

                if (index >= work.selections.len) return;

                const function = work.program.functions.at(index);
                work.selections[index] = if (function.stores.count() != 0) null else create(arena, function.expressions, function.body, work.plan) catch return work.failed.store(true, .monotonic);
            }
        }
    };

    var work = Selecting{ .program = program, .plan = plan, .arenas = arenas, .selections = try allocator.alloc(?[]bool, program.functions.count()) };

    @import("zx").parallel.spread(Selecting, &work, Selecting.run, @min(arenas.len, work.selections.len));

    if (work.failed.load(.monotonic)) return error.OutOfMemory;

    return work.selections;
}

fn statements(self: *Self, items: ir.Block) Error!void {
    if (items.len >= 2 and items.at(items.len - 1) == .result and items.at(items.len - 2) == .constant) {
        if (items.at(items.len - 1).result) |result| {
            const binding = items.at(items.len - 2).constant;

            try self.consume(binding.symbol, binding.value, result);
        }
    }

    for (0..items.len) |item_index| {
        const item = items.at(item_index);

        switch (item) {
            .evaluate => |id| {
                try self.iteration(id);
                try self.find(id);
            },
            .branch => |branch| {
                try self.find(branch.condition);
                try self.statements(branch.yes);
                try self.statements(branch.no);
            },
            .switch_stmt => |selection| {
                try self.find(selection.subject);

                for (0..selection.cases.len) |case_index| {
                    const case = selection.cases.at(case_index);

                    if (case.value) |value| try self.find(value);
                    try self.statements(case.body);
                }
            },
            .constant => |binding| try self.find(binding.value),
            .parallel => |calls| for (0..calls.len) |call_index| {
                const call = calls.at(call_index);

                try self.find(call.value);
            },
            .destructure => |binding| try self.find(binding.value),
            .store_set => |setter| try self.find(setter.value),
            .result => |value| if (value) |id| try self.find(id),
        }
    }
}

fn consume(self: *Self, symbol: ir.SymbolId, value: ir.ExprId, result: ir.ExprId) Error!void {
    if (self.program.expression(value).value != .iteration) return;
    if (!try @import("../../iteration_value/result.zig").candidate(self.allocator, self.program, .{ .symbol = symbol, .result = result })) return;
    try self.iteration(value);
}

fn iteration(self: *Self, id: ir.ExprId) Error!void {
    const value = self.program.expression(id).value;

    if (value != .iteration) return;

    const type_id = self.program.expression(value.iteration.initial).type_id;

    if (!ListPlan.supported(self.program, type_id) or !productList(self.program, type_id)) return;
    try self.mark(value.iteration.condition);
    try self.mark(value.iteration.body);
}

fn find(self: *Self, id: ir.ExprId) Error!void {
    if (self.seen[@backingInt(id)]) return;

    self.seen[@backingInt(id)] = true;

    const value = self.program.expression(id).value;

    switch (value) {
        .iteration, .capture, .task, .transform => return,
        .scope => |scope| {
            if (scope.bindings.len != 0) {
                const binding = scope.bindings.at(scope.bindings.len - 1);

                if (binding.symbol) |symbol| try self.consume(symbol, binding.value, scope.result);
            }

            for (0..scope.bindings.len) |record_index| {
                const binding = scope.bindings.at(record_index);

                if (binding.symbol == null) {
                    try self.iteration(binding.value);
                }
            }
        },
        else => {},
    }

    try self.walk(value, false);
}

fn mark(self: *Self, id: ir.ExprId) Error!void {
    if (self.marked[@backingInt(id)]) return;

    self.marked[@backingInt(id)] = true;

    try self.walk(self.program.expression(id).value, true);
}

fn walk(self: *Self, value: @FieldType(ir.ExpressionRow, "value"), marking: bool) Error!void {
    const children = @import("children.zig").init(value);

    for (0..children.len) |index| {
        const id = children.at(index);

        if (marking) try self.mark(id) else try self.find(id);
    }
}

fn productList(program: ir.Program, id: ir.TypeId) bool {
    return switch (program.typeOf(id)) {
        .list => |child| @import("../../iteration_layout/types_seed.zig").represented(program, child),
        .object => |fields| blk: {
            for (0..fields.len) |index| if (productList(program, fields.at(index).type_id)) break :blk true;

            break :blk false;
        },
        .tuple => |items| blk: {
            for (0..items.len) |index| if (productList(program, items.at(index))) break :blk true;

            break :blk false;
        },
        else => false,
    };
}

const ListPlan = struct {
    pub fn product(program: ir.Program, id: ir.TypeId) bool {
        return switch (program.typeOf(id)) {
            .scalar, .enumeration, .error_set, .native_reference => true,
            .optional => |child| product(program, child),
            .object => |fields| blk: {
                for (0..fields.len) |index| if (!product(program, fields.at(index).type_id)) break :blk false;

                break :blk true;
            },
            .tuple => |items| blk: {
                for (0..items.len) |index| if (!product(program, items.at(index))) break :blk false;

                break :blk true;
            },
            else => false,
        };
    }

    pub fn supported(program: ir.Program, id: ir.TypeId) bool {
        return switch (program.typeOf(id)) {
            .list, .optional => |child| product(program, child),
            .object => |fields| blk: {
                for (0..fields.len) |index| if (!supported(program, fields.at(index).type_id)) break :blk false;

                break :blk true;
            },
            .tuple => |items| blk: {
                for (0..items.len) |index| if (!supported(program, items.at(index))) break :blk false;

                break :blk true;
            },
            else => product(program, id),
        };
    }
};
