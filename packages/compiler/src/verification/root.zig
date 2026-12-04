const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const solver_session = @import("solver/session.zig");
const verify_op = zx.facade.Operation(@import("generated_execution_compiler_facade"), "VerifySymbolicProgram", "verify_symbolic_program");
pub const Query = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(verify_op.Output), "query")).optional.child);

pub fn hasContracts(program: *const zx.ir.Program) bool {
    return requiresProof(program, false, false);
}

pub fn requiresProof(program: *const zx.ir.Program, skip: bool, force: bool) bool {
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "VerificationRequirements", "verification_requirements");
    const Input = std.meta.Child(rule.Input);

    const input: Input = .{
        .skip = skip,
        .force = force,
        .root_count = program.contracts.count(),
        .functions = zx.columns.slice(@FieldType(Input, "functions"), program.functions.contracts),
    };

    var scratch = zx.Arena.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

    defer scratch.deinit();

    return zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;
}

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: union(enum) { query: Query, diagnostic: zx.Diagnostic },
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn generate(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    if (try frontend.validateIr(allocator, program)) |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } };

    const Input = std.meta.Child(verify_op.Input);
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const types = zx.columns.borrow(std.meta.Child(@FieldType(Input, "types")), &program.types);
    const symbols = zx.columns.borrow(std.meta.Child(@FieldType(Input, "symbols")), &program.symbols);
    const expressions = zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), &program.expressions);
    const control = zx.columns.borrow(std.meta.Child(@FieldType(Input, "control")), program.body.control);
    const contracts = zx.columns.borrow(std.meta.Child(@FieldType(Input, "contracts")), &program.contracts);
    const fns = &program.functions;

    const functions: Functions = .{
        .files = fns.files,
        .input_types = fns.input_types,
        .output_types = fns.output_types,
        .contracts = zx.columns.slice(@FieldType(Functions, "contracts"), fns.contracts),
        .native_modules = fns.native_modules,
        .symbols = zx.columns.slice(@FieldType(Functions, "symbols"), fns.symbols),
        .expressions = zx.columns.slice(@FieldType(Functions, "expressions"), fns.expressions),
        .control = zx.columns.slice(@FieldType(Functions, "control"), fns.control),
        .roots = fns.roots,
        .stores = zx.columns.slice(@FieldType(Functions, "stores"), fns.stores),
    };

    const input: Input = .{
        .file_name = program.file_name,
        .types = &types,
        .symbols = &symbols,
        .expressions = &expressions,
        .control = &control,
        .root_block = if (program.body.root) |id| @backingInt(id) else null,
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .contracts = &contracts,
        .stores = program.stores.count(),
        .type_only = program.type_only,
        .functions = &functions,
    };

    const outcome = verify_op.executeIn(arena.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return .{ .arena = arena, .value = .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid symbolic value shape" } } },
    };

    if (outcome.diagnostic) |issue| {
        return .{
            .arena = arena,
            .value = .{
                .diagnostic = .{
                    .code = if (issue.unsupported) .unsupported else .contract,
                    .span = .{ .start = 0, .end = 0 },
                    .message = issue.message,
                },
            },
        };
    }

    if (outcome.query) |q| return .{ .arena = arena, .value = .{ .query = q.* } };

    return .{ .arena = arena, .value = .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid symbolic value shape" } } };
}

pub const Options = struct {
    solver: ?[]const u8 = null,
    output: ?[]const u8 = null,
};

pub fn check(io: std.Io, backing_allocator: std.mem.Allocator, program: zx.ir.Program, sources: []const frontend.project.Source, entry: []const u8, options: Options, writer: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    var generated = try generate(backing_allocator, program);

    defer generated.deinit();

    const proof = @import("generated_publish_verification_proof");
    const Request = std.meta.Child(proof.Input);
    const Evidence = std.meta.Child(@typeInfo(@FieldType(Request, "evidence")).optional.child);
    const Solved = std.meta.Child(@typeInfo(@FieldType(Request, "solved")).optional.child);

    const solved_val: ?Solved = if (generated.value == .query) blk: {
        const q = generated.value.query;
        const out = try solver_session.solve(io, allocator, options.solver, q.feasibility, q.correctness);

        const v: @FieldType(Solved, "verdict") = switch (out.verdict) {
            .proved => .Proved, .counterexample => .Counterexample, .infeasible => .Infeasible, .unknown => .Unknown,
            .version_failed => .VersionFailed, .solver_failed => .SolverFailed, .invalid_response => .InvalidResponse,
        };

        break :blk .{ .verdict = v, .version = out.version, .pre_status = out.pre_status, .status = out.status, .model = out.model };
    } else null;

    const input: Request = .{
        .diagnostic = if (generated.value == .diagnostic) generated.value.diagnostic.message else null,
        .output = options.output,
        .solver = options.solver,
        .query = if (generated.value == .query) zx.columns.pointer(@typeInfo(@FieldType(Request, "query")).optional.child, @as(*const Query, &generated.value.query)) else null,
        .evidence = if (generated.value == .query and options.output != null) &try encodeEvidence(Evidence, allocator, sources, entry, &program) else null,
        .solved = if (solved_val) |*s| s else null,
    };

    const report = try proof.executeIn(allocator, &input, io);

    try writer.writeVecAll(try allocator.dupe([]const u8, report.fragments));

    return switch (report.failure orelse return report.proved) {
        .Version => error.SolverVersionFailed,
        .Solver => error.SolverFailed,
        .Response => error.InvalidSolverResponse,
        .Incomplete => unreachable,
    };
}

fn encodeEvidence(comptime Evidence: type, allocator: std.mem.Allocator, sources: []const frontend.project.Source, entry: []const u8, program: *const zx.ir.Program) std.mem.Allocator.Error!Evidence {
    return .{
        .sources = try zx.columns.bridge(@FieldType(Evidence, "sources"), allocator, sources),
        .entry = entry,
        .version = program.version,
        .types = try zx.columns.bridge(@FieldType(Evidence, "types"), allocator, program.types),
        .program = try std.json.Stringify.valueAlloc(allocator, program, .{ .whitespace = .indent_2 }),
    };
}
