const std = @import("std");
const ir = @import("zx").ir;
const Plan = InlinePlan;
const Mapping = @import("mapping.zig");
const Self = @This();

allocator: std.mem.Allocator,
plan: Plan,
depth: usize = 0,
expressions: ir.ExpressionStorage = .{},
control: ir.ControlStorage = .{},
costs: std.ArrayList(usize) = .empty,
symbols: ir.SymbolStorage = .{},
pub fn prepare(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!ir.Program {
    return prepareWithWorkspace(allocator, allocator, program);
}

/// Back the temporary rewrite with a workspace that can release its allocations before generation resumes.
pub fn prepareWithWorkspace(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!ir.Program {
    if (@import("genz_options").generated_analysis) return @import("generated.zig").prepare(allocator, workspace, program);
    if (program.functions.count() == 0) return program;

    const plan = try Plan.init(allocator, program);
    var result = program;
    var functions: ir.FunctionStorage = .{};

    errdefer functions.deinit(allocator);

    const arenas = try allocator.alloc(std.heap.ArenaAllocator, @import("zx").parallel.width());

    for (arenas) |*arena| arena.* = .init(std.heap.smp_allocator);

    defer for (arenas) |*arena| arena.deinit();

    const selections = try @import("selection.zig").functions(allocator, arenas, program, plan);

    for (0..program.functions.count(), selections) |index, selection| {
        var function = program.functions.at(index);

        transform: {
            const selected = selection orelse break :transform;

            const transformed = rebuild(allocator, plan, function.symbols, function.expressions, function.body, selected) catch |err| switch (err) {
                error.ExpansionLimit => break :transform,
                error.OutOfMemory => return error.OutOfMemory,
            };

            function.body = transformed.body;
            function.expressions = transformed.expressions;
            function.symbols = transformed.symbols;
        }

        try functions.append(allocator, function);
    }

    result.functions = try functions.finish(allocator);

    if (program.stores.count() != 0) return result;

    if (try @import("selection.zig").create(allocator, program.expressions, program.body, plan)) |selected| {
        const transformed = rebuild(allocator, plan, program.symbols, program.expressions, program.body, selected) catch |err| switch (err) {
            error.ExpansionLimit => return result,
            error.OutOfMemory => return error.OutOfMemory,
        };

        result.body = transformed.body;
        result.expressions = transformed.expressions;
        result.symbols = transformed.symbols;
    }

    return result;
}

const Rebuilt = struct { symbols: ir.SymbolTable, expressions: ir.ExpressionTable, body: ir.ControlBody };

fn rebuild(allocator: std.mem.Allocator, plan: Plan, symbols: ir.SymbolTable, expressions: ir.ExpressionTable, body: ir.ControlBody, selected: []const bool) Mapping.Error!Rebuilt {
    var unit = Self{ .allocator = allocator, .plan = plan };
    var mapping = try Mapping.init(&unit, symbols, expressions, selected);

    for (0..expressions.count()) |index| _ = try mapping.expression(@fromBackingInt(@intCast(index)));

    const root = try mapping.block(body.block());

    return .{ .body = try unit.control.finish(allocator, root), .expressions = try unit.expressions.finish(allocator), .symbols = try unit.symbols.finish(allocator) };
}

pub fn append(self: *Self, expression: ir.Expression) std.mem.Allocator.Error!ir.ExprId {
    const id: ir.ExprId = @fromBackingInt(@intCast(self.expressions.count()));
    _ = try self.expressions.append(self.allocator, expression);
    const cost = 1 + Cost.count(self.costs.items, self.expressions.at(@backingInt(id)).value);

    try self.costs.append(self.allocator, cost);

    return id;
}

pub fn symbol(self: *Self, item: ir.Symbol) std.mem.Allocator.Error!ir.SymbolId {
    const id: ir.SymbolId = @fromBackingInt(@intCast(self.symbols.count()));

    try self.symbols.append(self.allocator, item);

    return id;
}

pub const Cost = struct {
    const Children = @import("children.zig");
    const limit = InlinePlan.limit;

    pub fn count(costs: []const usize, value: @FieldType(ir.ExpressionRow, "value")) usize {
        const children = Children.init(value);
        var result: usize = 0;

        for (0..children.len) |index| result +|= costs[@backingInt(children.at(index))];

        return @min(limit + 1, result);
    }
};

pub const InlinePlan = struct {
    pub const limit = 4096;
    program: ir.Program,
    costs: []usize,
    pub fn init(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!InlinePlan {
        const pure = try @import("../value_call/analysis.zig").pureFunctions(allocator, program);
        const costs = try allocator.alloc(usize, program.functions.count());
        var self = InlinePlan{ .program = program, .costs = costs };

        @memset(costs, 0);

        for (0..program.functions.count()) |index| {
            const function = program.functions.at(index);

            if (!pure[index] or function.external != null or function.stores.count() != 0 or function.contracts.count() != 0) continue;
            if (primitive(program, function.input_type) and primitive(program, function.output_type)) continue;

            const input = program.typeOf(function.input_type);

            if (input == .scalar and input.scalar == .void) continue;
            if (!statements(function.body.block())) continue;

            var cost = function.expressions.count() + function.symbols.count() + 1;

            for (0..function.expressions.count()) |expression_index| {
                const child = @backingInt(function.expressions.callee(expression_index) orelse continue);

                if (child >= index) {
                    cost = limit + 1;

                    break;
                }

                cost +|= costs[child];
            }

            if (cost <= limit) self.costs[index] = cost;
        }

        return self;
    }

    pub fn accepts(self: InlinePlan, id: ir.FunctionId) bool {
        return self.costs[@backingInt(id)] != 0;
    }

    fn primitive(program: ir.Program, id: ir.TypeId) bool {
        return switch (program.typeOf(id)) {
            .scalar, .enumeration, .error_set, .native_reference => true,
            .optional => |child| primitive(program, child),
            else => false,
        };
    }

    fn statements(items: ir.Block) bool {
        for (0..items.len) |item_index| {
            const item = items.at(item_index);

            switch (item) {
                .constant, .evaluate, .destructure, .result => {},
                .branch => |branch| if (!statements(branch.yes) or !statements(branch.no)) return false,
                .switch_stmt => |selection| for (0..selection.cases.len) |case_index| {
                    const case = selection.cases.at(case_index);

                    if (!statements(case.body)) return false;
                },
                .parallel, .store_set => return false,
            }
        }

        return true;
    }
};
