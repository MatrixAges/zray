const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;
const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "FunctionFacts", "function_facts");
const Input = std.meta.Child(generated.Input);
const Collected = std.meta.Child(generated.Output);
const retain = zx.facade.Operation(@import("generated_genz_analysis_facade"), "FunctionFactsRetain", "function_facts_retain");
const failure = @import("../construction/publication.zig").failure;
const Program = std.meta.Child(@FieldType(Input, "program"));
const Boundaries = std.meta.Child(@FieldType(Input, "boundaries"));
const Analysis = @import("../function_analysis.zig");
const Summary = @FieldType(Analysis, "value");
const State = @FieldType(Summary, "state");

pub const ProgramView = struct {
    types: std.meta.Child(@FieldType(Program, "types")) = undefined,
    functions: std.meta.Child(@FieldType(Program, "functions")) = undefined,
    pub fn bind(self: *ProgramView, program: *const ir.Program) Program {
        self.types = ir.TypeTable.borrow(@TypeOf(self.types), program.types);
        self.functions = columns.borrow(@TypeOf(self.functions), &program.functions);

        return .{
            .types = &self.types,
            .functions = &self.functions,
            .symbols = columns.pointer(@FieldType(Program, "symbols"), &program.symbols),
            .stores = columns.pointer(@FieldType(Program, "stores"), &program.stores),
            .expressions = columns.pointer(@FieldType(Program, "expressions"), &program.expressions),
            .contracts = columns.pointer(@FieldType(Program, "contracts"), &program.contracts),
            .control = columns.pointer(@FieldType(Program, "control"), program.body.control),
            .root = if (program.body.root) |root| @backingInt(root) else null,
            .output_type = @backingInt(program.output_type),
        };
    }
};

/// Borrowed program views remain available until the analyzed result has been published.
pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error!Analysis {
    var scratch = std.heap.ArenaAllocator.init(workspace);

    defer scratch.deinit();

    const collected = try collect(scratch.allocator(), &program, exported);
    const retained = retain.executeIn(allocator, collected) catch |err| return failure(err);
    const join = @import("../../node/view.zig").join;
    const state = join(retained.value.state.*, .{ .keys = std.mem.bytesAsSlice([32]u8, retained.keys) });

    return .{
        .value = .{ .pure = retained.value.pure, .local = retained.value.local, .values = retained.value.values, .state = columns.view(State, state) },
        .entry_flags = columns.view(Analysis.Entry.Flags, retained.entry_flags),
        .io = retained.io,
        .process = retained.process,
        .tasks = retained.tasks,
        .errors = retained.errors,
        .return_allocations = retained.return_allocations,
        .layout_types = columns.slice(@FieldType(Analysis, "layout_types"), retained.layout_types),
        .identity_free = retained.identity_free,
        .fresh_outputs = retained.fresh_outputs,
        .constructed_outputs = retained.constructed_outputs,
        .grows = retained.grows,
        .uniqueness = undefined,
        .basis = undefined,
    };
}

pub fn summarize(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!Summary {
    var scratch = std.heap.ArenaAllocator.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

    defer scratch.deinit();

    const facts = try collect(scratch.allocator(), &program, &.{});
    const pure = try allocator.dupe(bool, facts.pure);

    errdefer allocator.free(pure);

    const local = try allocator.dupe(bool, facts.local);

    errdefer allocator.free(local);

    const values = try allocator.dupe(bool, facts.values);

    errdefer allocator.free(values);

    const selected = try allocator.dupe(bool, facts.selected);

    errdefer allocator.free(selected);

    const borrowed = try allocator.dupe(bool, facts.borrowed);

    errdefer allocator.free(borrowed);

    const unboxed = try allocator.dupe(bool, facts.unboxed);

    errdefer allocator.free(unboxed);

    const element_storage = try allocator.dupe(bool, facts.element_storage);

    errdefer allocator.free(element_storage);

    const keys = try allocator.dupe([32]u8, std.mem.bytesAsSlice([32]u8, facts.keys));

    errdefer allocator.free(keys);

    const queries = try allocator.dupe(State.Queries.Kind, columns.slice(@FieldType(State, "queries"), facts.state_queries));

    return .{ .pure = pure, .local = local, .values = values, .state = .{
        .selected = selected,
        .borrowed = borrowed,
        .unboxed = unboxed,
        .element_storage = element_storage,
        .keys = keys,
        .queries = queries,
    } };
}

fn collect(temporary: std.mem.Allocator, program: *const ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error!*const Collected {
    var program_view: ProgramView = .{};
    const view = program_view.bind(program);
    const error_functions = columns.borrow(std.meta.Child(@FieldType(Input, "error_functions")), &program.functions);

    comptime std.debug.assert(@typeInfo(ir.FunctionId).@"enum".tag_type == u32);

    const boundaries: Boundaries = .{
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .exported = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(exported)),
    };

    const input: Input = .{
        .program = &view,
        .error_functions = &error_functions,
        .boundaries = &boundaries,
    };

    return generated.executeIn(temporary, &input) catch |err| return failure(err);
}
