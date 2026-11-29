const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const analysis = @import("analysis.zig");

pub fn register(self: *Lower, statements: ir.Block) Lower.Error![]const ir.SymbolId {
    if (!self.value_output and !self.entry_flags.scalar) return &.{};

    var symbols: std.ArrayList(ir.SymbolId) = .empty;

    for (0..statements.len) |statement_index| {
        const statement = statements.at(statement_index);

        switch (statement) {
            .constant => |binding| {
                const type_id = self.program.symbols.at(@backingInt(binding.symbol)).type_id;

                if (@import("../state_value/root.zig").selected(self, type_id)) continue;
                if (self.program.typeOf(type_id) != .object or analysis.containsDescendant(self.program, self.program.output_type, type_id)) continue;
                if (self.stack_symbols.contains(binding.symbol)) continue;
                if (try borrowed(self, binding.symbol, binding.value)) continue;
                try symbols.append(self.allocator, binding.symbol);
                try self.stack_symbols.put(self.allocator, binding.symbol, {});
            },
            else => {},
        }
    }

    return symbols.toOwnedSlice(self.allocator);
}

pub fn borrowed(self: *Lower, symbol: ir.SymbolId, value: ir.ExprId) Lower.Error!bool {
    const type_id = self.program.symbols.at(@backingInt(symbol)).type_id;

    if (self.state_active and self.state_plan.represented(self.program, type_id)) return false;

    switch (self.program.expression(value).value) {
        .reference, .field, .tuple_field, .index, .optional_value => {},
        .call => |invocation| {
            const function = self.program.functions.at(@backingInt(invocation.function));

            return function.external != null or !self.constructed_outputs[@backingInt(invocation.function)];
        },
        else => return false,
    }

    if (!self.state_active or inputProjection(self.program, value)) return true;
    if (self.input_aliases == null) self.input_aliases = try InputAliases.expressions(self.allocator, self.program);
    if (self.input_aliases.?[@backingInt(value)]) return true;
    if (self.projected_symbols == null) self.projected_symbols = try Projections.symbols(self.allocator, self.program);

    return self.projected_symbols.?[@backingInt(symbol)];
}

pub fn optionalCall(self: *Lower, body: *std.ArrayList(node.Statement), symbol: ir.SymbolId, value: ir.ExprId, boundary: ir.TypeId) Lower.Error!?node.ExpressionId {
    if (self.state_active or !self.entry_flags.scalar or self.entry_flags.tasks or !self.used[@backingInt(symbol)]) return null;
    if (self.cache.contains(value) or self.plan.get(value).normalize or self.plan.get(value).renew) return null;

    const expression = self.program.expression(value);
    const result = self.program.typeOf(expression.type_id);

    if (result != .optional or expression.value != .call) return null;
    if (!self.state_plan.represented(self.program, expression.type_id)) return null;

    const child = self.program.typeOf(result.optional);

    if (child != .object and child != .tuple) return null;
    if (analysis.sharesAggregate(self.program, expression.type_id, boundary)) return null;

    const invocation = expression.value.call;

    if (!self.value_functions[@backingInt(invocation.function)]) return null;

    return try @import("../invocation/execute.zig").Value.borrowInvocation(self, body, invocation);
}

fn inputProjection(program: ir.Program, id: ir.ExprId) bool {
    var current = id;

    while (true) switch (program.expression(current).value) {
        .field, .tuple_field => |projection| current = projection.target,
        .optional_value => |child| current = child,
        .reference => |symbol| return @backingInt(symbol) == 0,
        else => return false,
    };
}

pub fn scope(self: *Lower, value: ir.ScopeRow, layout: bool) Lower.Error![]const ir.SymbolId {
    const layout_analysis = @import("../iteration_layout.zig");
    const value_analysis = @import("analysis.zig");
    var stacked: std.ArrayList(ir.SymbolId) = .empty;

    errdefer for (stacked.items) |symbol| {
        _ = self.stack_symbols.remove(symbol);
    };

    const result_type = self.program.expression(value.result).type_id;
    const local_root = layout and layout_analysis.aggregate(self, result_type);
    const projected = self.state_active and self.value_output;
    const scoped_locals = self.value_output or (self.entry_flags.scalar and !self.entry_flags.tasks);

    const scalar_entry = !layout and self.entry_flags.scalar and
        @import("../types.zig").Scalar.check(self.program.types, result_type);

    if ((local_root or projected) and self.projected_symbols == null) self.projected_symbols = try Projections.symbols(self.allocator, self.program);

    if (local_root or projected or scalar_entry or scoped_locals) {
        for (0..value.bindings.len) |record_index| {
            const binding = value.bindings.at(record_index);

            if (binding.symbol) |symbol| {
                const type_id = self.program.symbols.at(@backingInt(symbol)).type_id;
                const snapshot = local_root and type_id == result_type;
                const kind = self.program.typeOf(type_id);
                const borrowed_tuple = binding.borrow and kind == .tuple;
                const fresh_scalar = self.entry_flags.scalar and !self.entry_flags.tasks and self.program.expression(binding.value).value == .object;

                const local_aggregate = (self.value_output or fresh_scalar) and (kind == .object or borrowed_tuple) and
                    type_id != result_type and
                    !value_analysis.containsDescendant(self.program, result_type, type_id) and
                    !value_analysis.containsDescendant(self.program, self.program.output_type, type_id);

                if (scalar_entry and kind != .object and !borrowed_tuple) continue;

                if (!snapshot and !scalar_entry and !local_aggregate and
                    !((projected or local_root) and self.projected_symbols.?[@backingInt(symbol)])) continue;

                if (@import("../state_value/root.zig").selected(self, type_id)) continue;
                if (!layout_analysis.aggregate(self, type_id) or self.stack_symbols.contains(symbol)) continue;

                const borrowed_alias = binding.borrow and kind == .object and switch (self.program.expression(binding.value).value) {
                    .reference, .field, .tuple_field, .index, .optional_value => true,
                    else => false,
                };

                if (borrowed_alias or try borrowed(self, symbol, binding.value)) continue;
                try stacked.append(self.allocator, symbol);
                try self.stack_symbols.put(self.allocator, symbol, {});
            }
        }
    }

    return stacked.items;
}

pub const InputAliases = struct {
    pub fn expressions(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]const bool {
        if (@import("genz_options").generated_analysis) {
            const generated = @import("generated_input_aliases");
            const Input = std.meta.Child(generated.Input);
            const columns = @import("zx").columns;

            return generated.executeIn(allocator, &.{
                .names = program.symbols.names,
                .expressions = columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
                .control = columns.pointer(@FieldType(Input, "control"), program.body.control),
            }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };
        }

        return seed(allocator, program);
    }
    fn seed(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]const bool {
        const bindings = try allocator.alloc(?ir.ExprId, program.symbols.count());

        defer allocator.free(bindings);

        const repeated = try allocator.alloc(bool, program.symbols.count());

        defer allocator.free(repeated);
        @memset(bindings, null);
        @memset(repeated, false);

        const control = program.body.control;

        for (control.constant_symbols, control.constant_values) |symbol, value| bind(bindings, repeated, @fromBackingInt(symbol), @fromBackingInt(value));

        for (0..program.expressions.count()) |index| switch (program.expressions.at(index).value) {
            .scope => |expression_scope| for (0..expression_scope.bindings.len) |position| {
                const binding = expression_scope.bindings.at(position);

                if (binding.symbol) |symbol| bind(bindings, repeated, symbol, binding.value);
            },
            else => {},
        };

        const result = try allocator.alloc(bool, program.expressions.count());

        @memset(result, false);

        for (result, 0..) |*alias, index| alias.* = switch (program.expressions.at(index).value) {
            .field, .tuple_field => |projection| @backingInt(projection.target) < index and result[@backingInt(projection.target)],
            .optional_value => |child| @backingInt(child) < index and result[@backingInt(child)],
            .reference => |symbol| reference: {
                const position = @backingInt(symbol);

                if (position == 0) break :reference true;
                if (repeated[position]) break :reference false;

                const value = bindings[position] orelse break :reference false;

                break :reference @backingInt(value) < index and result[@backingInt(value)];
            },
            else => false,
        };

        return result;
    }

    fn bind(bindings: []?ir.ExprId, repeated: []bool, symbol: ir.SymbolId, value: ir.ExprId) void {
        const index = @backingInt(symbol);

        if (bindings[index] != null) repeated[index] = true;

        bindings[index] = value;
    }
};

pub const Projections = struct {
    const Children = @import("../inline_call/seed/children.zig");
    const Self = @This();
    const Error = std.mem.Allocator.Error;
    allocator: std.mem.Allocator,
    program: ir.Program,
    projected: []bool,
    observed: []bool,
    bindings: []?ir.ExprId,
    pending: std.ArrayList(ir.ExprId) = .empty,
    pub fn symbols(allocator: std.mem.Allocator, program: ir.Program) Error![]const bool {
        if (@import("genz_options").generated_analysis) {
            const generated = @import("generated_value_projections");
            const Input = std.meta.Child(generated.Input);
            const columns = @import("zx").columns;

            return generated.executeIn(allocator, &.{
                .names = program.symbols.names,
                .expressions = columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
                .control = columns.pointer(@FieldType(Input, "control"), program.body.control),
            }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };
        }

        return seed(allocator, program);
    }
    fn seed(allocator: std.mem.Allocator, program: ir.Program) Error![]const bool {
        var self = Self{
            .allocator = allocator,
            .program = program,
            .projected = try allocator.alloc(bool, program.symbols.count()),
            .observed = try allocator.alloc(bool, program.expressions.count()),
            .bindings = try allocator.alloc(?ir.ExprId, program.symbols.count()),
        };

        defer allocator.free(self.observed);
        defer allocator.free(self.bindings);
        defer self.pending.deinit(allocator);
        @memset(self.projected, true);
        @memset(self.observed, false);
        @memset(self.bindings, null);

        for (0..program.expressions.count()) |index| {
            const value = program.expressions.at(index).value;

            switch (value) {
                .field, .tuple_field, .reference => {},
                .conditional => |branch| try self.observe(branch.condition),
                .match_expr => |selection| {
                    if (selection.subject) |subject| try self.observe(subject);
                    for (0..selection.arms.len) |position| try self.observe(selection.arms.at(position).condition);
                },
                .scope => |expression_scope| {
                    try self.observe(expression_scope.result);

                    for (0..expression_scope.bindings.len) |position| {
                        const binding = expression_scope.bindings.at(position);

                        if (binding.symbol) |symbol| try self.bind(symbol, binding.value) else try self.observe(binding.value);
                    }
                },
                else => {
                    const children = Children.init(value);

                    for (0..children.len) |position| try self.observe(children.at(position));

                    if (value == .task) for (value.task.captures) |symbol| {
                        self.projected[@backingInt(symbol)] = false;
                    };
                },
            }
        }

        const control = program.body.control;

        for (control.constant_symbols, control.constant_values) |symbol, value| try self.bind(@fromBackingInt(symbol), @fromBackingInt(value));

        inline for (.{ "evaluations", "parallel_values", "destructure_values", "branch_conditions", "selection_subjects", "setter_values" }) |name| {
            for (@field(control, name)) |value| try self.observe(@fromBackingInt(value));
        }

        inline for (.{ "case_values", "results" }) |name| {
            for (@field(control, name)) |value| if (value) |id| try self.observe(@fromBackingInt(id));
        }

        for (self.projected, self.bindings) |projected, binding| {
            if (!projected) if (binding) |value| try self.observe(value);
        }

        while (self.pending.pop()) |id| switch (program.expression(id).value) {
            .reference => |symbol| {
                self.projected[@backingInt(symbol)] = false;

                if (self.bindings[@backingInt(symbol)]) |binding| try self.observe(binding);
            },
            .conditional => |branch| {
                try self.observe(branch.yes);
                try self.observe(branch.no);
            },
            .match_expr => |selection| {
                try self.observe(selection.fallback);
                for (0..selection.arms.len) |position| try self.observe(selection.arms.at(position).result);
            },
            .scope => |expression_scope| try self.observe(expression_scope.result),
            else => {},
        };

        return self.projected;
    }
    fn observe(self: *Self, id: ir.ExprId) Error!void {
        if (self.observed[@backingInt(id)]) return;

        self.observed[@backingInt(id)] = true;

        try self.pending.append(self.allocator, id);
    }

    fn bind(self: *Self, symbol: ir.SymbolId, value: ir.ExprId) Error!void {
        if (self.bindings[@backingInt(symbol)]) |previous| {
            self.projected[@backingInt(symbol)] = false;

            try self.observe(previous);
            try self.observe(value);
        } else self.bindings[@backingInt(symbol)] = value;
    }
};
