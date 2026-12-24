const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;
const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "FunctionFacts", "function_facts");
const Input = zx.facade.DerefOne(generated.Input);
const Collected = zx.facade.DerefOne(generated.Output);
const retain = @import("generated_genz_exports").function_facts_retain;
const failure = @import("../render.zig").mapFacadeError;
const Program = zx.facade.DerefField(Input, "program");
const Boundaries = zx.facade.DerefField(Input, "boundaries");
const Analysis = @import("../function_analysis.zig");
const Summary = @FieldType(Analysis, "value");
const State = @FieldType(Summary, "state");
const Error = @import("../render.zig").Error;

pub const ProgramView = struct {
    const Functions = zx.facade.DerefField(Program, "functions");
    const FunctionsExtField = @FieldType(Functions, "external");

    types: zx.facade.DerefField(Program, "types") = undefined,
    functions: Functions = undefined,
    functions_external: zx.facade.DerefOne(FunctionsExtField) = undefined,
    pub fn bind(self: *ProgramView, program: *const ir.Program) Program {
        self.types = ir.TypeTable.borrow(@TypeOf(self.types), program.types);

        ir.FunctionTable.bind(Functions, &self.functions, &self.functions_external, &program.functions);

        return .{
            .types = zx.facade.ref(@FieldType(Program, "types"), &self.types),
            .functions = zx.facade.ref(@FieldType(Program, "functions"), &self.functions),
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

pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId) Error!Analysis {
    _ = workspace;

    const retained = try runFacts(allocator, std.heap.page_allocator, &program, exported, @import("generated_genz_exports").function_facts_retain);

    return .{
        .value = toSummary(retained),
        .entry_flags = columns.view(Analysis.Entry.Flags, retained.entry_flags),
        .io = retained.io,
        .process = retained.process,
        .tasks = retained.tasks,
        .callee_allocates = retained.callee_allocates,
        .callee_drop_safe = retained.callee_drop_safe,
        .opaque_types = retained.opaque_types,
        .internal_functions = retained.internal_functions,
        .errors = retained.errors,
        .return_allocations = retained.return_allocations,
        .layout_types = columns.slice(@FieldType(Analysis, "layout_types"), retained.layout_types),
        .identity_free = retained.identity_free,
        .fresh_outputs = retained.fresh_outputs,
        .constructed_outputs = retained.constructed_outputs,
        .heap_first = retained.heap_first,
        .heap_flags = retained.heap_flags,
        .grows = retained.grows,
        .uniqueness = undefined,
        .basis = undefined,
    };
}

pub fn summarize(allocator: std.mem.Allocator, program: ir.Program) Error!Summary {
    const backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;

    return toSummary(try runFacts(allocator, backing, &program, &.{}, @import("generated_genz_exports").function_facts_summarize));
}

fn Joined(comptime Left: type, comptime Right: type) type {
    const left = @typeInfo(Left).@"struct".field_names;
    const right = @typeInfo(Right).@"struct".field_names;
    const names = left ++ right;
    var types: [names.len]type = undefined;

    for (left, 0..) |name, index| types[index] = @FieldType(Left, name);

    for (right, left.len..) |name, index| {
        if (@hasField(Left, name)) @compileError("AST column views overlap");

        types[index] = @FieldType(Right, name);
    }

    return @Struct(.auto, null, names, &types, &@splat(.{}));
}

fn join(left: anytype, right: anytype) Joined(@TypeOf(left), @TypeOf(right)) {
    var result: Joined(@TypeOf(left), @TypeOf(right)) = undefined;

    inline for (@typeInfo(@TypeOf(left)).@"struct".field_names) |name| @field(result, name) = @field(left, name);
    inline for (@typeInfo(@TypeOf(right)).@"struct".field_names) |name| @field(result, name) = @field(right, name);

    return result;
}

fn toSummary(retained: anytype) Summary {
    const state = join(zx.facade.val(retained.value.state), .{ .keys = std.mem.bytesAsSlice([32]u8, retained.keys) });

    return .{ .pure = retained.value.pure, .local = retained.value.local, .values = retained.value.values, .state = columns.view(State, state) };
}

fn runFacts(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: *const ir.Program, exported: []const ir.FunctionId, comptime func: anytype) Error!@typeInfo(@typeInfo(@TypeOf(func)).@"fn".return_type.?).error_union.payload {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const collected = try collect(scratch.allocator(), program, exported);

    return zx.columns.invoke(func, allocator, &collected) catch |err| return failure(err);
}

fn collect(temporary: std.mem.Allocator, program: *const ir.Program, exported: []const ir.FunctionId) Error!generated.Output {
    var program_view: ProgramView = .{};
    const view = program_view.bind(program);
    const ErrorFunctions = zx.facade.DerefField(Input, "error_functions");
    const ErrorExtField = @FieldType(ErrorFunctions, "external");
    var error_functions: ErrorFunctions = undefined;
    var error_functions_ext: zx.facade.DerefOne(ErrorExtField) = undefined;

    ir.FunctionTable.bind(ErrorFunctions, &error_functions, &error_functions_ext, &program.functions);
    comptime std.debug.assert(@typeInfo(ir.FunctionId).@"enum".tag_type == u32);

    const all_exported = if (program.c_exports.len != 0) blk: {
        const buf = try temporary.alloc(ir.FunctionId, exported.len + program.c_exports.len);

        @memcpy(buf[0..exported.len], exported);

        for (program.c_exports, buf[exported.len..]) |exp, *dst| dst.* = exp.function_id;

        break :blk buf;
    } else exported;

    const boundaries: Boundaries = .{
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .exported = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(all_exported)),
    };

    const input: Input = .{
        .program = zx.facade.ref(@FieldType(Input, "program"), &view),
        .error_functions = zx.facade.ref(@FieldType(Input, "error_functions"), &error_functions),
        .boundaries = zx.facade.ref(@FieldType(Input, "boundaries"), &boundaries),
    };

    return generated.executeValue(temporary, input) catch |err| return failure(err);
}
