const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;
const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "FunctionFacts", "function_facts");
const part_op = zx.facade.Operation(@import("generated_genz_analysis_facade"), "FunctionFactsPart", "function_facts_part");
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

    const retained = if (@import("builtin").single_threaded or zx.parallel.width() <= 1)
        try runFacts(allocator, std.heap.page_allocator, &program, exported, retain)

    else blk: {
        var parts: [7]Part = @splat(.{});

        defer for (&parts) |*part| part.arena.deinit();

        const collected = try collect(parts[5].arena.allocator(), &program, exported, &parts);

        break :blk columns.invoke(retain, allocator, &collected) catch |err| return failure(err);
    };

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

fn runFacts(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: *const ir.Program, exported: []const ir.FunctionId, comptime func: anytype) Error!@typeInfo(@typeInfo(@TypeOf(func)).@"fn".return_type.?).error_union.payload {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const collected = try collect(scratch.allocator(), program, exported, null);

    return zx.columns.invoke(func, allocator, &collected) catch |err| return failure(err);
}

fn collect(temporary: std.mem.Allocator, program: *const ir.Program, exported: []const ir.FunctionId, parts: ?*[7]Part) Error!generated.Output {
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

    if (!@import("builtin").single_threaded and parts != null) return collectParts(parts.?, input);

    return generated.executeValue(temporary, input) catch |err| return failure(err);
}

const Part = struct {
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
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

fn collectParts(parts: *[7]Part, input: Input) Error!Collected {
    {
        const err_thread = std.Thread.spawn(.{}, Part.run, .{ &parts[6], part_op.Input{ .Errors = input } }) catch null;

        defer if (err_thread) |t| t.join();

        if (err_thread == null) parts[6].run(.{ .Errors = input });

        try Part.runBatch(parts[0..2], &.{ .{ .Core = input }, .{ .Static = input } });

        const base = .{ input, (try parts[0].out).Core, (try parts[1].out).Static };

        try Part.runBatch(parts[2..5], &.{ .{ .EntryHeap = join(@FieldType(part_op.Input, "EntryHeap"), base) }, .{ .DropSafe = join(@FieldType(part_op.Input, "DropSafe"), base) }, .{ .Identity = join(@FieldType(part_op.Input, "Identity"), base) } });
    }

    const core, const errs, const static = .{ (try parts[0].out).Core, (try parts[6].out).Errors, (try parts[1].out).Static };

    parts[5].run(.{ .Allocates = join(@FieldType(part_op.Input, "Allocates"), .{ input, core, errs }) });

    return join(Collected, .{ core, errs, static, (try parts[2].out).EntryHeap, .{ .callee_allocates = (try parts[5].out).Allocates, .callee_drop_safe = (try parts[3].out).DropSafe, .identity_free = (try parts[4].out).Identity } });
}
