const std = @import("std");
const ir = @import("zx").ir;
const calls = @import("../entry_flags/seed.zig").callsWithin;
const parallel = @import("../entry_flags/seed.zig").parallel;

pub fn functions(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]bool {
    const summary = try analyze(allocator, program);

    allocator.free(summary.pure);
    allocator.free(summary.local);
    allocator.free(summary.state.selected);
    allocator.free(summary.state.borrowed);
    allocator.free(summary.state.keys);
    allocator.free(summary.state.queries);
    allocator.free(summary.state.element_storage);

    return summary.values;
}

pub const Summary = struct { pure: []const bool, local: []const bool, values: []const bool, state: @import("../state_value/analysis.zig") };

pub fn analyze(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!Summary {
    return analyzeExported(allocator, program, &.{});
}

pub fn analyzeExported(allocator: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error!Summary {
    const pure = try allocator.alloc(bool, program.functions.count());

    errdefer allocator.free(pure);

    const local = try allocator.alloc(bool, program.functions.count());

    errdefer allocator.free(local);

    const eligible = try allocator.alloc(bool, program.functions.count());

    errdefer allocator.free(eligible);

    for (0..program.functions.count()) |index| {
        const function = program.functions.at(index);
        pure[index] = isPure(program, function, pure[0..index]);
        local[index] = if (function.external != null) NativeBoundary.isolated(program, function) else function.stores.count() == 0 and !parallel(function.body.block()) and calls(function.expressions, function.contracts, local[0..index], index);
    }

    const state = try @import("../state_value/analysis.zig").create(allocator, program, local, exported);

    errdefer allocator.free(state.selected);
    errdefer allocator.free(state.borrowed);
    errdefer allocator.free(state.keys);
    errdefer allocator.free(state.queries);
    errdefer allocator.free(state.element_storage);

    for (0..program.functions.count()) |index| {
        const function = program.functions.at(index);

        eligible[index] = local[index] and (program.typeOf(function.output_type) == .object or (function.external == null and (state.represented(program, function.output_type) or state.represented(program, function.input_type) or state.inlineRows(program, function.input_type))));
    }

    return .{ .pure = pure, .local = local, .values = eligible, .state = state };
}

/// Which functions are pure, without the value-state facts `analyze` also derives.
pub fn pureFunctions(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]bool {
    const pure = try allocator.alloc(bool, program.functions.count());

    for (pure, 0..) |*target, index| target.* = isPure(program, program.functions.at(index), pure[0..index]);

    return pure;
}

/// Whether `function` is pure, given whether each function before it is.
fn isPure(program: ir.Program, function: ir.Function, before: []const bool) bool {
    if (function.external != null) return NativeBoundary.valueBoundary(program, function);

    return function.stores.count() == 0 and !parallel(function.body.block()) and calls(function.expressions, function.contracts, before, before.len);
}

pub fn sharesAggregate(program: ir.Program, input: ir.TypeId, output: ir.TypeId) bool {
    if (@import("genz_options").generated_analysis) return Relations.shared(program, input, output);

    const value = program.typeOf(input);

    if ((value == .object or value == .tuple) and contains(program, output, input)) return true;

    return switch (value) {
        .optional, .list => |child| sharesAggregate(program, child, output),
        .object => |fields| blk: {
            for (0..fields.len) |index| if (sharesAggregate(program, fields.at(index).type_id, output)) break :blk true;

            break :blk false;
        },
        .tuple => |children| blk: {
            for (0..children.len) |index| if (sharesAggregate(program, children.at(index), output)) break :blk true;

            break :blk false;
        },
        else => false,
    };
}

pub fn containsDescendant(program: ir.Program, parent: ir.TypeId, root: ir.TypeId) bool {
    if (@import("genz_options").generated_analysis) return Relations.descendant(program, parent, root);

    return switch (program.typeOf(parent)) {
        .optional, .list => |child| contains(program, child, root),
        .tuple => |children| blk: {
            for (0..children.len) |view_index| {
                const child = children.at(view_index);

                if (contains(program, child, root)) break :blk true;
            }

            break :blk false;
        },
        .object => |fields| blk: {
            for (0..fields.len) |item_index| {
                const field = fields.at(item_index);

                if (contains(program, field.type_id, root)) break :blk true;
            }

            break :blk false;
        },
        else => false,
    };
}

fn contains(program: ir.Program, child: ir.TypeId, root: ir.TypeId) bool {
    return child == root or containsDescendant(program, child, root);
}

const Relations = struct {
    const zx = @import("zx");

    pub fn descendant(program: ir.Program, parent: ir.TypeId, root: ir.TypeId) bool {
        return query(@import("generated_type_descendant"), program, .{ .parent = @backingInt(parent), .root = @backingInt(root) });
    }

    pub fn shared(program: ir.Program, input: ir.TypeId, output: ir.TypeId) bool {
        return query(@import("generated_type_shared"), program, .{ .input = @backingInt(input), .output = @backingInt(output) });
    }

    fn query(comptime entry: type, program: ir.Program, arguments: anytype) bool {
        const Input = std.meta.Child(entry.Input);
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), program.types);

        const input: Input = input: {
            var value: Input = undefined;
            value.types = &types;

            inline for (@typeInfo(@TypeOf(arguments)).@"struct".field_names) |name| @field(value, name) = @field(arguments, name);

            break :input value;
        };

        var fixed = std.heap.FixedBufferAllocator.init(&.{});

        return zx.columns.invoke(entry.executeValue, fixed.allocator(), &input) catch @panic("invalid type relation query");
    }
};

pub const Fresh = struct {
    pub fn functions(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]bool {
        const values = try allocator.alloc(bool, program.functions.count());

        for (values, 0..) |*value, index| {
            const function = program.functions.at(index);
            value.* = check(function.expressions, function.body.block());
        }

        return values;
    }

    pub fn check(expressions: ir.ExpressionTable, statements: ir.Block) bool {
        for (0..statements.len) |statement_index| {
            const statement = statements.at(statement_index);

            switch (statement) {
                .result => |result| {
                    var id = result orelse return false;

                    while (true) switch (expressions.at(@backingInt(id)).value) {
                        .scope => |scope| id = scope.result,
                        .object, .tuple => break,
                        else => return false,
                    };
                },
                .branch => |branch| if (!check(expressions, branch.yes) or !check(expressions, branch.no)) return false,
                .switch_stmt => |selection| for (0..selection.cases.len) |case_index| {
                    const case = selection.cases.at(case_index);

                    if (!check(expressions, case.body)) return false;
                },
                else => {},
            }
        }

        return true;
    }
};

const NativeBoundary = struct {
    pub fn valueBoundary(program: ir.Program, function: ir.Function) bool {
        return boundary(program, function, false);
    }

    pub fn isolated(program: ir.Program, function: ir.Function) bool {
        return boundary(program, function, true);
    }

    fn boundary(program: ir.Program, function: ir.Function, borrowed: bool) bool {
        const external = function.external orelse return false;

        if (borrowed and (external.io_argument or external.process_argument)) return false;
        if (function.stores.count() != 0 or !outputLeaf(program, function.output_type)) return false;

        if (external.expand_tuple) {
            const input = program.typeOf(function.input_type);

            if (input != .tuple) return false;

            for (0..input.tuple.len) |view_index| {
                const child = input.tuple.at(view_index);

                if (!inputValue(program, child, borrowed)) return false;
            }

            return true;
        }

        return inputValue(program, function.input_type, borrowed);
    }
    fn outputLeaf(program: ir.Program, id: ir.TypeId) bool {
        return switch (program.typeOf(id)) {
            .scalar, .enumeration, .error_set, .native_reference => true,
            .optional => |child| outputLeaf(program, child),
            .list => |child| outputLeaf(program, child),
            else => false,
        };
    }

    fn inputValue(program: ir.Program, id: ir.TypeId, borrowed: bool) bool {
        const input = program.typeOf(id);

        if (!borrowed or input != .object) return inputLeaf(program, id, borrowed);

        for (0..input.object.len) |index| {
            if (!inputLeaf(program, input.object.at(index).type_id, true)) return false;
        }

        return true;
    }

    fn inputLeaf(program: ir.Program, id: ir.TypeId, borrowed: bool) bool {
        return switch (program.typeOf(id)) {
            .scalar => |scalar| borrowed or scalar != .string,
            .enumeration, .error_set, .native_reference => true,
            .optional => |child| inputLeaf(program, child, borrowed),
            .list => |child| borrowed and inputLeaf(program, child, true),
            else => false,
        };
    }
};
