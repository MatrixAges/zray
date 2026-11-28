const std = @import("std");
const zx = @import("zx");
const Conditions = @import("conditions.zig");
const frontend = @import("frontend");

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: union(enum) { query: Conditions.Query, diagnostic: zx.Diagnostic },
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn generate(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    if (try @import("frontend").validateIr(allocator, program)) |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } };

    var symbolic = std.heap.ArenaAllocator.init(allocator);

    defer symbolic.deinit();

    var scratch = zx.Arena.init(allocator);

    defer scratch.deinit();

    var reporter: zx.Reporter = .{};
    var conditions = Conditions{ .allocator = symbolic.allocator(), .scratch = &scratch, .program = program, .reporter = &reporter };

    const query = conditions.generate(arena.allocator(), allocator) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic orelse .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid symbolic value shape" } } };
    };

    return .{ .arena = arena, .value = .{ .query = query } };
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

    const query = switch (generated.value) {
        .query => |query| query,
        .diagnostic => Conditions.Query{ .feasibility = "", .correctness = "", .inputs = &.{} },
    };

    const symbols = zx.memory.borrowTextColumn("symbol", query.inputs);
    const paths = zx.memory.borrowTextColumn("path", query.inputs);
    const Request = std.meta.Child(proof.Input);
    const EvidenceInput = std.meta.Child(@FieldType(Request, "evidence"));

    const evidence = if (generated.value == .query)
        try encodeEvidence(EvidenceInput, allocator, sources, entry, query.inputs, &program)
    else
        EvidenceInput{ .sources = "", .entry = "", .version = "", .types = "", .inputs = "", .program = "" };

    const input: Request = .{
        .diagnostic = if (generated.value == .diagnostic) generated.value.diagnostic.message else null,
        .output = options.output,
        .solver = options.solver,
        .feasibility = query.feasibility,
        .correctness = query.correctness,
        .bindings = &.{ .symbols = @ptrCast(&symbols), .paths = @ptrCast(&paths), .count = query.inputs.len },
        .evidence = &evidence,
    };

    const report = try proof.executeIn(allocator, &input, io);

    for (report.fragments) |fragment| try writer.writeAll(fragment);

    return switch (report.verdict) {
        .Proved => true,
        .Unsupported, .Counterexample, .Infeasible, .Unknown => false,
        .VersionFailed => error.SolverVersionFailed,
        .SolverFailed => error.SolverFailed,
        .InvalidResponse => error.InvalidSolverResponse,
        .Continue => unreachable,
    };
}

const Template = struct { path: []const u8, source: []const u8 };
const Span = struct { end: u64, start: u64 };

const Origin = struct {
    expanded: *const Span,
    path: []const u8,
    reference: *const Span,
    source: []const u8,
};

const Source = struct {
    original: ?[]const u8,
    path: []const u8,
    source: []const u8,
    template_origins: []const *const Origin,
    templates: []const *const Template,
};

const Binding = struct { path: []const u8, symbol: []const u8, type_id: u32 };

fn encodeEvidence(comptime Evidence: type, allocator: std.mem.Allocator, sources: []const frontend.project.Source, entry: []const u8, inputs: []const Conditions.Input, program: *const zx.ir.Program) std.mem.Allocator.Error!Evidence {
    const source_rows = try zx.columns.bridge([]const *const Source, allocator, sources);
    const input_rows = try bindingRows([]const *const Binding, allocator, inputs);

    return .{
        .sources = try jsonMember(allocator, source_rows),
        .entry = try jsonMember(allocator, entry),
        .version = try jsonMember(allocator, program.version),
        .types = try jsonMember(allocator, &program.types),
        .inputs = try jsonMember(allocator, input_rows),
        .program = try jsonMember(allocator, program),
    };
}

fn jsonMember(allocator: std.mem.Allocator, value: anytype) std.mem.Allocator.Error![]const u8 {
    const nested = try std.json.Stringify.valueAlloc(allocator, [_]@TypeOf(value){value}, .{ .whitespace = .indent_2 });

    // Keep the indentation of a nested value while dropping the array delimiters.
    return nested["[\n  ".len .. nested.len - "\n]".len];
}

fn bindingRows(comptime Rows: type, allocator: std.mem.Allocator, inputs: []const Conditions.Input) std.mem.Allocator.Error!Rows {
    const Row = std.meta.Child(std.meta.Elem(Rows));
    const values = try allocator.alloc(Row, inputs.len);
    const pointers = try allocator.alloc(*const Row, inputs.len);

    for (inputs, values, pointers) |input, *row, *pointer| {
        row.* = .{
            .symbol = input.symbol,
            .path = input.path,
            .type_id = @backingInt(input.type_id),
        };

        pointer.* = row;
    }

    return pointers;
}
