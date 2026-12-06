const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;
const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "FunctionFacts", "function_facts");
const Input = zx.facade.DerefOne(generated.Input);
const Collected = zx.facade.DerefOne(generated.Output);
const retain = @import("generated_genz_exports").function_facts_retain;
const failure = @import("../construction/publication.zig").failure;
const Program = zx.facade.DerefField(Input, "program");
const Boundaries = zx.facade.DerefField(Input, "boundaries");
const Analysis = @import("../function_analysis.zig");
const Summary = @FieldType(Analysis, "value");
const State = @FieldType(Summary, "state");

pub const ProgramView = struct {
    const Functions = zx.facade.DerefField(Program, "functions");
    const FunctionsExtField = @FieldType(Functions, "external");

    types: zx.facade.DerefField(Program, "types") = undefined,
    functions: Functions = undefined,
    functions_external: zx.facade.DerefOne(FunctionsExtField) = undefined,
    pub fn bind(self: *ProgramView, allocator: std.mem.Allocator, program: *const ir.Program) std.mem.Allocator.Error!Program {
        self.types = ir.TypeTable.borrow(@TypeOf(self.types), program.types);

        try ir.FunctionTable.bindAlloc(Functions, allocator, &self.functions, &self.functions_external, &program.functions);

        return .{
            .types = zx.facade.ref(@FieldType(Program, "types"), &self.types),
            .functions = zx.facade.ref(@FieldType(Program, "functions"), &self.functions),
            .symbols = columns.pointer(@FieldType(Program, "symbols"), &program.symbols),
            .stores = columns.pointer(@FieldType(Program, "stores"), &program.stores),
            .expressions = columns.pointer(@FieldType(Program, "expressions"), &program.expressions),
            .contracts = try columns.borrowAlloc(@FieldType(Program, "contracts"), allocator, &program.contracts),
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
    const retained = retain(allocator, collected) catch |err| return failure(err);
    const join = @import("../../node/view.zig").join;
    const state = join(zx.facade.val(retained.value.state), .{ .keys = std.mem.bytesAsSlice([32]u8, retained.keys) });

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
    const retained = @import("generated_genz_exports").function_facts_summarize(allocator, facts) catch |err| return failure(err);
    const state = @import("../../node/view.zig").join(zx.facade.val(retained.value.state), .{ .keys = std.mem.bytesAsSlice([32]u8, retained.keys) });

    return .{ .pure = retained.value.pure, .local = retained.value.local, .values = retained.value.values, .state = columns.view(State, state) };
}

fn collect(temporary: std.mem.Allocator, program: *const ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error!generated.Output {
    var program_view: ProgramView = .{};
    const view = try program_view.bind(temporary, program);
    const ErrorFunctions = zx.facade.DerefField(Input, "error_functions");
    const ErrorExtField = @FieldType(ErrorFunctions, "external");
    var error_functions: ErrorFunctions = undefined;
    var error_functions_ext: zx.facade.DerefOne(ErrorExtField) = undefined;

    try ir.FunctionTable.bindAlloc(ErrorFunctions, temporary, &error_functions, &error_functions_ext, &program.functions);

    comptime std.debug.assert(@typeInfo(ir.FunctionId).@"enum".tag_type == u32);

    const boundaries: Boundaries = .{
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .exported = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(exported)),
    };

    const input: Input = .{
        .program = zx.facade.ref(@FieldType(Input, "program"), &view),
        .error_functions = zx.facade.ref(@FieldType(Input, "error_functions"), &error_functions),
        .boundaries = zx.facade.ref(@FieldType(Input, "boundaries"), &boundaries),
    };

    return generated.executeValue(temporary, input) catch |err| return failure(err);
}
