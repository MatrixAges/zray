const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;
const facade_mod = @import("generated_genz_analysis_facade");
const generated = zx.facade.Operation(facade_mod, "FunctionFacts", "function_facts");
const part_op = zx.facade.Operation(facade_mod, "FunctionFactsPart", "function_facts_part");
const Input = zx.facade.DerefOne(generated.Input);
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

    types: zx.facade.DerefField(Program, "types") = undefined,
    functions: Functions = undefined,
    functions_external: zx.facade.DerefField(Functions, "external") = undefined,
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

    return runFacts(Analysis, allocator, &program, exported);
}

pub fn summarize(allocator: std.mem.Allocator, program: ir.Program) Error!Summary {
    return runFacts(Summary, allocator, &program, &.{});
}

fn join(comptime Target: type, sources: anytype) Target {
    var result: Target = undefined;

    inline for (@typeInfo(Target).@"struct".field_names) |name| {
        comptime var matches: usize = 0;

        inline for (sources) |source| {
            if (!@hasField(@TypeOf(source), name)) continue;

            @field(result, name) = columns.view(@FieldType(Target, name), @field(source, name));

            matches += 1;
        }

        if (matches != 1) @compileError("Expected one source for analysis field " ++ name);
    }

    return result;
}

fn toSummary(retained: anytype) Summary {
    const keys = std.mem.bytesAsSlice([32]u8, retained.keys);
    const state = join(State, .{ zx.facade.val(retained.value.state), .{ .keys = keys } });

    return .{ .pure = retained.value.pure, .local = retained.value.local, .values = retained.value.values, .state = state };
}

fn runFacts(comptime Result: type, allocator: std.mem.Allocator, program: *const ir.Program, exported: []const ir.FunctionId) Error!Result {
    var scratch = zx.Arena.init(std.heap.page_allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    var program_view: ProgramView = .{};
    const view = program_view.bind(program);
    const ErrorFunctions = zx.facade.DerefField(Input, "error_functions");
    var error_functions: ErrorFunctions = undefined;
    var error_functions_ext: zx.facade.DerefField(ErrorFunctions, "external") = undefined;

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

    if (Result == Analysis and !@import("builtin").single_threaded and zx.parallel.width() > 1)
        return collectParts(allocator, input);

    const collected = generated.executeValue(temporary, input) catch |err| return failure(err);
    const func = if (Result == Summary) @import("generated_genz_exports").function_facts_summarize else retain;
    const retained = columns.invoke(func, allocator, &collected) catch |err| return failure(err);

    if (Result == Summary) return toSummary(retained);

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

const Part = struct {
    arena: zx.Arena = .init(std.heap.page_allocator),
    out: Error!part_op.Output = undefined,
    fn run(self: *Part, req: part_op.Input) void {
        self.out = part_op.executeValue(self.arena.allocator(), req) catch |err| failure(err);
    }

    fn runBatch(parts: []Part, reqs: []const part_op.Input) Error!void {
        const Batch = struct {
            p: []Part,
            r: []const part_op.Input,
            fn step(s: *@This(), i: usize) void {
                s.p[i].run(s.r[i]);
            }
        };

        var b: Batch = .{ .p = parts, .r = reqs };

        zx.parallel.runTasks(Batch, &b, Batch.step, reqs.len);

        for (parts) |*part| _ = try part.out;
    }
};

fn collectParts(allocator: std.mem.Allocator, input: Input) Error!Analysis {
    var parts: [7]Part = @splat(.{});

    defer parts[0].arena.deinit();
    defer parts[5].arena.deinit();
    defer parts[6].arena.deinit();

    const static, const early = batch: {
        const err_thread = std.Thread.spawn(.{}, Part.run, .{ &parts[6], part_op.Input{ .Errors = input } }) catch null;

        defer if (err_thread) |t| t.join();
        defer for (parts[1..5]) |*part| part.arena.deinit();

        if (err_thread == null) parts[6].run(.{ .Errors = input });

        try Part.runBatch(parts[0..2], &.{ .{ .Core = input }, .{ .Static = input } });

        const base = .{ input, (try parts[0].out).Core, (try parts[1].out).Static };

        try Part.runBatch(parts[2..5], &.{
            .{ .EntryHeap = join(@FieldType(part_op.Input, "EntryHeap"), base) },
            .{ .DropSafe = join(@FieldType(part_op.Input, "DropSafe"), base) },
            .{ .Identity = join(@FieldType(part_op.Input, "Identity"), base) },
        });

        const heap = (try parts[2].out).EntryHeap;

        const rows = .{
            .entry_flags = columns.view(Analysis.Entry.Flags, heap.entry_flags),
            .heap_first = heap.heap_first,
            .heap_flags = heap.heap_flags,
            .callee_drop_safe = (try parts[3].out).DropSafe,
            .identity_free = (try parts[4].out).Identity,
        };

        break :batch .{
            try columns.own(allocator, (try parts[1].out).Static, .{}),
            try columns.own(allocator, rows, .{}),
        };
    };

    const core = (try parts[0].out).Core;
    const errs = (try parts[6].out).Errors;

    parts[5].run(.{ .Allocates = join(@FieldType(part_op.Input, "Allocates"), .{ input, core, errs }) });

    const late = try columns.own(allocator, .{
        .callee_allocates = (try parts[5].out).Allocates,
        .internal_functions = errs.internal_functions,
        .return_allocations = errs.return_allocations,
    }, .{});

    const kept = try columns.own(allocator, core, .{});

    const state: State = .{
        .element_storage = kept.element_storage,
        .state_elements = kept.state_elements,
        .selected = kept.selected,
        .borrowed = kept.borrowed,
        .unboxed = kept.unboxed,
        .val_aliases_abi = kept.val_aliases_abi,
        .view_aliases_abi = kept.view_aliases_abi,
        .keys = std.mem.bytesAsSlice([32]u8, kept.keys),
        .queries = columns.slice(@FieldType(State, "queries"), kept.state_queries),
    };

    const groups = try parts[6].arena.allocator().alloc([]const []const u8, errs.groups.len);

    for (groups, errs.groups) |*dst, group| dst.* = (try columns.own(allocator, .{ .items = group }, .{})).items;

    const errors = try allocator.alloc(?[]const []const u8, errs.error_groups.len);

    for (errors, errs.error_groups) |*dst, id| dst.* = if (id) |index| groups[index] else null;

    return join(Analysis, .{ static, early, late, .{
        .value = Summary{ .pure = kept.pure, .local = kept.local, .values = kept.values, .state = state },
        .grows = kept.grows,
        .errors = @as(@FieldType(Analysis, "errors"), errors),
        .uniqueness = @as(@FieldType(Analysis, "uniqueness"), undefined),
        .basis = @as(@FieldType(Analysis, "basis"), undefined),
    } });
}
