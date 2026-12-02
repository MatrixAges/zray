const std = @import("std");
const zx = @import("zx");
const NodeId = @import("../node.zig").ExpressionId;
const Lower = @import("lower.zig");
pub const modules = @import("modules.zig");
pub const state = @import("state.zig");
pub const io = @import("entry_flags/seed.zig").Io;
pub const value_call = @import("invocation/execute.zig").Value;
pub const state_value = @import("state_value/root.zig");
pub const capabilities = @import("entry_flags/seed.zig").Io.Capabilities;
pub const tasks = @import("tasks/worker.zig").TaskStart;
pub const references = @import("references.zig");
pub const names = @import("names.zig");
pub const function_analysis = @import("function_analysis.zig");
pub const constant_namespace = "zx.constants";

pub fn prepare(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!zx.ir.Program {
    return prepareWithWorkspace(allocator, allocator, program);
}

/// Unchanged columns borrow the input program. Replacements belong to the output allocator.
pub fn prepareWithWorkspace(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!zx.ir.Program {
    if (!generated) return program;

    _ = workspace;

    const ir = zx.ir;
    const plan = @import("generated_inline_prepare");
    const publish = @import("generated_inline_publish");
    var scratch = zx.Arena.init(std.heap.page_allocator);

    defer scratch.deinit();

    var program_view: @import("function_analysis/generated.zig").ProgramView = .{};
    const source = program_view.bind(&program);
    const failure = @import("construction/publication.zig").failure;
    const changes = (plan.executeIn(scratch.allocator(), &.{ .program = &source }) catch |err| return failure(err)) orelse return program;
    const columns = publish.executeIn(allocator, changes) catch |err| return failure(err);
    var result = program;

    result.symbols = zx.columns.view(ir.SymbolTable, columns.entry.symbols);
    result.expressions = zx.columns.view(ir.ExpressionTable, columns.entry.expressions);

    result.body = .{
        .control = zx.columns.pointer(*const ir.ControlTable, columns.entry.control),
        .root = if (columns.entry.root) |root| @fromBackingInt(root) else null,
    };

    const functions = columns.functions.*;

    inline for (@typeInfo(@TypeOf(functions)).@"struct".field_names) |name| {
        @field(result.functions, name) = zx.columns.view(@FieldType(ir.FunctionTable, name), @field(functions, name));
    }

    return result;
}

pub fn emit(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error![]u8 {
    return (try render(allocator, program, false, false)).source;
}

/// `allocator` and its parents must be threadsafe.
pub fn emitConcurrent(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error![]u8 {
    return (try render(allocator, program, true, false)).source;
}

pub fn bundle(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!Bundle {
    return render(allocator, program, false, true);
}

/// `allocator` and its parents must be threadsafe.
pub fn bundleConcurrent(allocator: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!Bundle {
    return render(allocator, program, true, true);
}

fn render(allocator: std.mem.Allocator, program: zx.ir.Program, comptime concurrent: bool, comptime with_types: bool) std.mem.Allocator.Error!Bundle {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    var lower = try initializePreparedWithConcurrency(temporary, allocator, try prepareWithWorkspace(temporary, allocator, program), concurrent);
    const types = if (with_types) try modules.TypeBundle.render(allocator, &lower) else &.{};

    errdefer if (with_types) allocator.free(types);

    lower.shared_types = with_types;

    return .{ .source = try @import("../render.zig").renderStored(allocator, lower.builder.nodes, try lower.declarations()), .types = types };
}

pub const Bundle = struct {
    source: []u8,
    types: []u8,
    pub fn deinit(self: Bundle, allocator: std.mem.Allocator) void {
        allocator.free(self.source);
        allocator.free(self.types);
    }
};

/// Workspace backs short-lived analysis storage that is released before the lowering arena.
pub fn initialize(temporary: std.mem.Allocator, workspace: std.mem.Allocator, source: zx.ir.Program) std.mem.Allocator.Error!Lower {
    return initializePrepared(temporary, workspace, try prepareWithWorkspace(temporary, workspace, source));
}

pub fn initializePrepared(temporary: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program) std.mem.Allocator.Error!Lower {
    return initializePreparedWithConcurrency(temporary, workspace, program, false);
}

fn initializePreparedWithConcurrency(temporary: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, comptime concurrent: bool) std.mem.Allocator.Error!Lower {
    const basis = try temporary.create(Analysis.Uniqueness.Basis);
    basis.* = try .create(temporary, workspace, program, null);

    const facts = if (concurrent)
        try Analysis.analyzeConcurrent(temporary, workspace, program, &.{}, basis, null)
    else
        try Analysis.analyze(temporary, workspace, program, &.{}, basis, null);

    return initializeAnalyzed(temporary, workspace, program, facts, null, !program.type_only);
}

const TypeScratch = @import("types.zig").TypeScratch;
const Analysis = @import("function_analysis.zig");
const generated = @import("genz_options").generated_analysis;

pub fn initializeAnalyzed(temporary: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, facts: Analysis, scratch: ?*TypeScratch, body: bool) std.mem.Allocator.Error!Lower {
    const options = @as(u2, @intFromBool(scratch != null)) << 1 | @intFromBool(body);

    return switch (options) {
        inline else => |form| initializeWorkspace(temporary, workspace, program, facts, scratch, form & 2 != 0, form & 1 != 0),
    };
}

fn initializeWorkspace(temporary: std.mem.Allocator, workspace: std.mem.Allocator, program: zx.ir.Program, facts: Analysis, scratch: ?*TypeScratch, comptime reusable: bool, comptime body: bool) std.mem.Allocator.Error!Lower {
    const count = program.types.count();
    const borrowed: TypeScratch.Columns = if (generated and reusable) try scratch.?.prepare(count) else .{};
    const builder = try @import("../builder.zig").init(temporary);

    const columns = if (generated) borrowed else TypeScratch.Columns{
        .abi_types = try temporary.alloc(NodeId, count),
        .abi_layouts = try temporary.alloc(NodeId, count),
    };

    const expr_scratch = try temporary.create(zx.Arena);
    expr_scratch.* = .init(temporary);

    var lowering: Lower = .{
        .allocator = temporary,
        .workspace = workspace,
        .expr_scratch = expr_scratch,
        .program = program,
        .entry_flags = facts.entry_flags,
        .builder = builder,
        .types = columns.abi_types,
        .layouts = columns.abi_layouts,
        .type_scratch = if (generated and reusable) scratch else null,
        .state_types = columns.state_types,
        .state_layouts = columns.state_layouts,
        .view_types = columns.views,
        .state_plan = facts.value.state,
        .layout_types = facts.layout_types,
        .slot_counts = facts.basis.slots.counts,
        .growth_functions = facts.grows,
        .io_functions = facts.io,
        .process_functions = facts.process,
        .task_functions = facts.tasks,
        .function_errors = if (facts.errors.len == program.functions.count()) facts.errors else null,
        .value_functions = facts.value.values,
        .pure_functions = facts.value.pure,
        .identity_free_functions = facts.identity_free,
        .local_functions = facts.value.local,
        .fresh_outputs = facts.fresh_outputs,
        .constructed_outputs = facts.constructed_outputs,
        .plans = facts.uniqueness.functions,
        .plan = facts.uniqueness.entry,
    };

    if (body) try @import("functions/context.zig").reserve(&lowering);

    return lowering;
}

pub const partition = struct {
    const options = @import("genz_options");
    pub const available = if (@hasDecl(options, "partition_groups")) options.partition_groups else options.generated_analysis;

    pub const Input = struct {
        callees: []const []const u32,
        sizes: []const u64,
        roots: []const u32,
        partitions: u32,
    };
    pub const Plan = struct {
        owners: []const u64,
        members: []const []const u32,
    };
    pub fn plan(allocator: std.mem.Allocator, graph: Input) std.mem.Allocator.Error!Plan {
        if (!available) unreachable;

        const entry = @import("generated_partition_groups");

        const output = zx.columns.invoke(entry.executeValue, allocator, &graph) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => std.debug.panic("partition grouping failed: {s}", .{@errorName(err)}),
        };

        return .{ .owners = output.owners, .members = output.members };
    }
};
