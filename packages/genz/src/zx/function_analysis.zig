const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
pub const Uniqueness = @import("uniqueness/root.zig");
const Self = @This();
pub const LayoutType = std.meta.Elem(@FieldType(zx.facade.DerefOptionalField(zx.facade.DerefOne(zx.facade.Operation(@import("generated_execution_genz_heavy_facade"), "LowerParallel", "lower_parallel").Input), "scope"), "layouts"));

pub const Entry = struct {
    pub const Flags = zx.facade.DerefOne(zx.facade.Operation(@import("generated_execution_genz_facade"), "AnalysisReentry", "analysis_reentry").Output);

    pub const Functions = struct {
        self_function: ?ir.FunctionId = null,
        local: []const bool,
        pure: []const bool,
        io: []const bool,
        process: []const bool,
        tasks: []const bool,
        state_queries: @FieldType(@import("state_value/analysis.zig"), "queries"),
    };
    pub fn analyze(workspace: std.mem.Allocator, program: ir.Program, functions: Functions) std.mem.Allocator.Error!Flags {
        const generated = zx.facade.Operation(@import("generated_execution_genz_facade"), "AnalysisReentry", "analysis_reentry");
        const Input = zx.facade.DerefOne(generated.Input);
        var scratch = std.heap.ArenaAllocator.init(workspace);

        defer scratch.deinit();

        const types = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), program.types);

        const input: Input = .{
            .types = zx.facade.ref(@FieldType(Input, "types"), &types),
            .stores = zx.columns.pointer(@FieldType(Input, "stores"), &program.stores),
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
            .contracts = zx.columns.borrow(@FieldType(Input, "contracts"), &program.contracts),
            .control = zx.columns.pointer(@FieldType(Input, "control"), program.body.control),
            .root = if (program.body.root) |root| @backingInt(root) else null,
            .input_type = @backingInt(program.input_type),
            .output_type = @backingInt(program.output_type),
            .self_function = if (functions.self_function) |id| @as(?u64, @backingInt(id)) else null,
            .local = functions.local,
            .pure = functions.pure,
            .io = functions.io,
            .process = functions.process,
            .tasks = functions.tasks,
            .state_queries = zx.columns.slice(@typeInfo(@FieldType(Input, "state_queries")).optional.child, functions.state_queries),
        };

        const output = zx.columns.invoke(generated.executeValue, scratch.allocator(), &input) catch |err| return @import("construction/publication.zig").failure(err);

        return zx.columns.view(Flags, output);
    }
};

value: @import("value_call/analysis.zig").Summary,
entry_flags: Entry.Flags,
io: []const bool,
process: []const bool,
/// Functions that start tasks, themselves or through their callees.
tasks: []const bool,
/// The errors each function raises, null where unknown.
errors: []const ?[]const []const u8 = &.{},
return_allocations: []const bool,
layout_types: []const LayoutType = &.{},
/// The pure functions that compare no represented aggregates by identity, themselves or through their callees.
identity_free: []const bool = &.{},
/// The functions whose output holds no part of their input.
fresh_outputs: []const bool = &.{},
constructed_outputs: []const bool = &.{},
grows: []const bool = &.{},
uniqueness: Uniqueness.Result,
basis: *const Uniqueness.Basis,
/// Replaces the entry plan for a body sharing the types and functions of the original analysis.
pub fn reentry(self: *Self, allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!void {
    self.entry_flags = try Entry.analyze(workspace, program, .{ .local = self.value.local, .pure = self.value.pure, .io = self.io, .process = self.process, .tasks = self.tasks, .state_queries = self.value.state.queries });
    self.uniqueness.entry = try Uniqueness.analyzeEntry(allocator, workspace, program, self.basis);
}

pub const Owned = struct {
    arena: std.heap.ArenaAllocator,
    value: Self,
    pub fn deinit(self: *Owned) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn create(backing: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error!Owned {
    return createRemembered(backing, program, &.{}, null);
}

/// Facts that also reuse and extend the body analyses `memo` remembers from earlier programs.
pub fn createRemembered(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, memo: ?*Uniqueness.Memo) std.mem.Allocator.Error!Owned {
    return createWithConcurrency(backing, program, exported, memo, false, false);
}

/// `backing` and every allocator behind `memo` must be threadsafe; this call exclusively borrows `memo`.
pub fn createRememberedConcurrent(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, memo: ?*Uniqueness.Memo) std.mem.Allocator.Error!Owned {
    return createWithConcurrency(backing, program, exported, memo, true, false);
}

/// `backing` must be threadsafe. Skips demand/growth-copy rounds for conflict-only audits.
pub fn createAuditConcurrent(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error!Owned {
    return createWithConcurrency(backing, program, exported, null, true, true);
}

fn createWithConcurrency(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, memo: ?*Uniqueness.Memo, comptime concurrent: bool, comptime skip_demand: bool) std.mem.Allocator.Error!Owned {
    var arena = std.heap.ArenaAllocator.init(backing);

    errdefer arena.deinit();

    const owned = arena.allocator();
    const basis = try owned.create(Uniqueness.Basis);
    const value = try analyzeFrom(owned, backing, program, exported, .{ .build = basis }, memo, concurrent, skip_demand);

    return .{ .arena = arena, .value = value };
}

pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Uniqueness.Basis, memo: ?*Uniqueness.Memo) std.mem.Allocator.Error!Self {
    return analyzeFrom(allocator, workspace, program, exported, .{ .ready = basis }, memo, false, false);
}

/// All allocators must be threadsafe, including shared parents and those behind the exclusively borrowed `memo`.
pub fn analyzeConcurrent(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Uniqueness.Basis, memo: ?*Uniqueness.Memo) std.mem.Allocator.Error!Self {
    return analyzeFrom(allocator, workspace, program, exported, .{ .ready = basis }, memo, true, false);
}

/// The basis uniqueness reads, or where to build it alongside function facts.
pub const Source = union(enum) {
    ready: *const Uniqueness.Basis,
    build: *Uniqueness.Basis,
    pub fn basis(self: Source) *const Uniqueness.Basis {
        return switch (self) {
            .ready => |value| value,
            .build => |value| value,
        };
    }
};

fn analyzeFrom(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, source: Source, memo: ?*Uniqueness.Memo, comptime concurrent: bool, comptime skip_demand: bool) std.mem.Allocator.Error!Self {
    var building = BasisBuild{ .allocator = allocator, .workspace = workspace, .program = &program, .source = source, .memo = memo };
    const plan = schedule(source, concurrent);
    const thread = if (plan.basis == .Concurrent) std.Thread.spawn(.{}, BasisBuild.run, .{&building}) catch null else null;

    if (plan.basis != .Ready and thread == null) building.run();

    const facts = @import("function_analysis/generated.zig").analyze(allocator, workspace, program, exported);
    var value = try facts;

    zx.profile.mark("05a_facts_done");

    if (thread) |worker| worker.join();
    try building.result;

    zx.profile.mark("05b_basis_joined");

    value.basis = source.basis();

    value.uniqueness = if (skip_demand)
        try Uniqueness.analyzeConcurrentSkipDemand(allocator, workspace, program, exported, value.basis, value.return_allocations)

    else if (plan.concurrent_ownership)
        try Uniqueness.analyzeConcurrent(allocator, workspace, program, exported, value.basis, value.return_allocations, memo)
    else
        try Uniqueness.analyze(allocator, workspace, program, exported, value.basis, value.return_allocations, memo);

    zx.profile.mark("05c_uniqueness_done");

    return value;
}

const schedule_entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "AnalysisWorkflow", "analysis_workflow");
const Schedule = zx.facade.DerefOne(schedule_entry.Output);

fn schedule(source: Source, concurrent: bool) Schedule {
    var storage: [1024]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);
    const input: zx.facade.DerefOne(schedule_entry.Input) = .{ .build = source == .build, .concurrent = concurrent };

    return zx.facade.val(zx.columns.invoke(schedule_entry.executeValue, fixed.allocator(), &input) catch unreachable);
}

pub const BasisBuild = struct {
    allocator: std.mem.Allocator,
    workspace: std.mem.Allocator,
    program: *const ir.Program,
    source: Source,
    memo: ?*Uniqueness.Memo,
    result: std.mem.Allocator.Error!void = {},
    pub fn run(self: *BasisBuild) void {
        self.result = switch (self.source) {
            .ready => {},
            .build => |basis| init(self, basis),
        };
    }

    fn init(self: *BasisBuild, basis: *Uniqueness.Basis) std.mem.Allocator.Error!void {
        basis.* = try Uniqueness.Basis.create(self.allocator, self.workspace, self.program.*, self.memo);
    }
};
