const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
pub const Uniqueness = @import("uniqueness/root.zig");
const Self = @This();

pub const Entry = struct {
    pub const Flags = if (@import("genz_options").generated_analysis)
        std.meta.Child(@import("generated_entry_flags").Output)
    else
        @import("entry_flags/seed.zig").Flags;

    pub const Functions = struct {
        self_function: ?ir.FunctionId = null,
        local: []const bool,
        pure: []const bool,
        io: []const bool,
        process: []const bool,
        tasks: []const bool,
    };

    pub fn analyze(workspace: std.mem.Allocator, program: ir.Program, functions: Functions) std.mem.Allocator.Error!Flags {
        if (!@import("genz_options").generated_analysis) return @import("entry_flags/seed.zig").analyze(program, functions);

        const generated = @import("generated_entry_flags");
        const Input = std.meta.Child(generated.Input);
        var scratch = std.heap.ArenaAllocator.init(workspace);

        defer scratch.deinit();

        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), program.types);

        const input: Input = .{
            .types = &types,
            .stores = zx.columns.pointer(@FieldType(Input, "stores"), &program.stores),
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), &program.expressions),
            .contracts = zx.columns.pointer(@FieldType(Input, "contracts"), &program.contracts),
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
        };

        const output = zx.columns.invoke(generated.executeValue, scratch.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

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
layout_types: []const @import("iteration_layout.zig").Generated.Type = &.{},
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
    if (@import("genz_options").generated_analysis) return Workflow.refresh(.{
        .allocator = allocator,
        .workspace = workspace,
        .program = &program,
        .source = .{ .ready = self.basis },
        .memo = null,
    }, self);

    self.entry_flags = try Entry.analyze(workspace, program, .{ .local = self.value.local, .pure = self.value.pure, .io = self.io, .process = self.process, .tasks = self.tasks });
    self.uniqueness.entry = try Uniqueness.analyzeEntry(allocator, workspace, program, self.basis);
}

pub fn hasValueEntry(self: Self) bool {
    return self.entry_flags.value;
}

pub fn hasStateEntry(self: Self, program: ir.Program) bool {
    if (!@import("genz_options").generated_analysis) return !program.type_only and self.entry_flags.value and !self.entry_flags.tasks and
        (self.value.state.represented(program, program.output_type) or self.value.state.represented(program, program.input_type) or self.value.state.inlineRows(program, program.input_type));

    return @import("entry.zig").Policy.select(.{
        .tasks = self.entry_flags.tasks,
        .enabled = self.entry_flags.value,
        .type_only = program.type_only,
        .represented_input = self.value.state.represented(program, program.input_type) or self.value.state.inlineRows(program, program.input_type),
        .represented_output = self.value.state.represented(program, program.output_type),
        .output_kind = @fromBackingInt(@intCast(program.types.kinds[@backingInt(program.output_type)])),
    }).state;
}

/// Whether the entry of `program` has `executeIn`: a body that starts tasks shares its allocator between threads, so
/// it runs in the arena `execute` lends alone.
pub fn hasAllocatorEntry(self: Self) bool {
    if (!@import("genz_options").generated_analysis) return !self.entry_flags.tasks;

    return @import("entry.zig").Policy.allocator(self.entry_flags.tasks);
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
    return createExported(backing, program, &.{});
}

/// Facts for a program whose `exported` functions the host also calls directly.
pub fn createExported(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error!Owned {
    return createRemembered(backing, program, exported, null);
}

/// Facts that also reuse and extend the body analyses `memo` remembers from earlier programs.
pub fn createRemembered(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, memo: ?*Uniqueness.Memo) std.mem.Allocator.Error!Owned {
    return createWithConcurrency(backing, program, exported, memo, false);
}

/// `backing` and every allocator behind `memo` must be threadsafe; this call exclusively borrows `memo`.
pub fn createRememberedConcurrent(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, memo: ?*Uniqueness.Memo) std.mem.Allocator.Error!Owned {
    return createWithConcurrency(backing, program, exported, memo, true);
}

fn createWithConcurrency(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, memo: ?*Uniqueness.Memo, comptime concurrent: bool) std.mem.Allocator.Error!Owned {
    var arena = std.heap.ArenaAllocator.init(backing);

    errdefer arena.deinit();

    const owned = arena.allocator();
    const basis = try owned.create(Uniqueness.Basis);
    const value = try analyzeFrom(owned, backing, program, exported, .{ .build = basis }, memo, concurrent);

    return .{ .arena = arena, .value = value };
}

pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Uniqueness.Basis, memo: ?*Uniqueness.Memo) std.mem.Allocator.Error!Self {
    return analyzeFrom(allocator, workspace, program, exported, .{ .ready = basis }, memo, false);
}

/// All allocators must be threadsafe, including shared parents and those behind the exclusively borrowed `memo`.
pub fn analyzeConcurrent(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Uniqueness.Basis, memo: ?*Uniqueness.Memo) std.mem.Allocator.Error!Self {
    return analyzeFrom(allocator, workspace, program, exported, .{ .ready = basis }, memo, true);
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

fn analyzeFrom(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, source: Source, memo: ?*Uniqueness.Memo, comptime concurrent: bool) std.mem.Allocator.Error!Self {
    var building = BasisBuild{ .allocator = allocator, .workspace = workspace, .program = &program, .source = source, .memo = memo };

    if (@import("genz_options").generated_analysis) return Workflow.build(building, exported, concurrent);

    const thread: ?std.Thread = if (concurrent and source == .build) std.Thread.spawn(.{}, BasisBuild.run, .{&building}) catch null else null;

    if (thread == null) building.run();

    const others = remainingSeed(allocator, program, exported);

    if (thread) |running| running.join();

    var value = try others;

    try building.result;

    value.basis = source.basis();

    value.uniqueness = if (concurrent)
        try Uniqueness.analyzeConcurrent(allocator, workspace, program, exported, value.basis, value.return_allocations, memo)

    else
        try Uniqueness.analyze(allocator, workspace, program, exported, value.basis, value.return_allocations, memo);

    value.entry_flags = try Entry.analyze(workspace, program, .{ .local = value.value.local, .pure = value.value.pure, .io = value.io, .process = value.process, .tasks = value.tasks });

    return value;
}

/// Each function's output holds no part of its input when the input is no descendant of it; every function walks the
/// types under its output once, marking them with its own round.
fn freshOutputs(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]const bool {
    const result = try allocator.alloc(bool, program.functions.count());
    const seen = try allocator.alloc(u32, program.types.count());
    var pending: std.ArrayList(ir.TypeId) = .empty;

    defer allocator.free(seen);
    defer pending.deinit(allocator);
    @memset(seen, 0);

    for (result, 1..) |*fresh, round| {
        const function = program.functions.at(round - 1);

        pending.clearRetainingCapacity();

        try children(allocator, program, function.output_type, &pending);

        fresh.* = while (pending.pop()) |id| {
            if (id == function.input_type) break false;
            if (seen[@backingInt(id)] == round) continue;

            seen[@backingInt(id)] = @intCast(round);

            try children(allocator, program, id, &pending);
        } else true;
    }

    return result;
}

fn children(allocator: std.mem.Allocator, program: ir.Program, id: ir.TypeId, pending: *std.ArrayList(ir.TypeId)) std.mem.Allocator.Error!void {
    switch (program.typeOf(id)) {
        .optional, .list => |child| try pending.append(allocator, child),
        .tuple => |items| for (0..items.len) |index| try pending.append(allocator, items.at(index)),
        .object => |fields| for (0..fields.len) |index| try pending.append(allocator, fields.at(index).type_id),
        else => {},
    }
}

/// Every fact but the uniqueness plans.
fn remainingSeed(allocator: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error!Self {
    const value = try @import("value_call/analysis.zig").analyzeExported(allocator, program, exported);
    const errors = try @import("zx").error_effects.perFunction(allocator, program.types, program.functions);
    const return_allocations = try allocator.alloc(bool, errors.len);

    for (return_allocations, program.functions.native_modules, errors) |*allowed, native, names| {
        allowed.* = native == null and @import("functions/context.zig").allowsAllocation(names);
    }

    return .{
        .value = value,
        .io = try @import("entry_flags/seed.zig").Io.functions(allocator, program),
        .process = try @import("entry_flags/seed.zig").Io.Capabilities.functions(allocator, program, .process),
        .tasks = try @import("allocator_seed.zig").Tasks.functions(allocator, program),
        .fresh_outputs = try freshOutputs(allocator, program),
        .constructed_outputs = try @import("value_call/analysis.zig").Fresh.functions(allocator, program),
        .identity_free = try @import("iteration_layout/seed.zig").Identity.functions(allocator, program, value.pure),
        .errors = errors,
        .return_allocations = return_allocations,
        .entry_flags = undefined,
        .uniqueness = undefined,
        .basis = undefined,
    };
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

pub const Workflow = struct {
    const Analysis = Self;
    const facts = @import("function_analysis/generated.zig");
    const failure = @import("construction/publication.zig").failure;
    const Error = std.mem.Allocator.Error;

    pub fn build(work: Analysis.BasisBuild, exported: []const ir.FunctionId, concurrent: bool) Error!Analysis {
        const entry = @import("generated_analysis_workflow");
        const input: std.meta.Child(entry.Input) = .{ .build = work.source == .build, .concurrent = concurrent };
        var scheduler = std.heap.ArenaAllocator.init(work.workspace);

        defer scheduler.deinit();

        const steps = entry.executeIn(scheduler.allocator(), &input) catch |err| return failure(err);
        var output: Analysis = undefined;

        try run(work, exported, &output, steps);

        return output;
    }
    pub fn refresh(work: Analysis.BasisBuild, output: *Analysis) Error!void {
        const entry = @import("generated_analysis_reentry");
        var scheduler = std.heap.ArenaAllocator.init(work.workspace);

        defer scheduler.deinit();

        const steps = entry.executeIn(scheduler.allocator(), {}) catch |err| return failure(err);

        try run(work, &.{}, output, steps);
    }
    fn run(work: Analysis.BasisBuild, exported: []const ir.FunctionId, output: *Analysis, steps: anytype) Error!void {
        var basis = work;
        var thread: ?std.Thread = null;

        defer if (thread) |worker| worker.join();

        for (steps) |step| switch (step) {
            .StartBasis => {
                thread = std.Thread.spawn(.{}, Analysis.BasisBuild.run, .{&basis}) catch null;

                if (thread == null) basis.run();
            },
            .BuildBasis => basis.run(),
            .CollectFacts => output.* = try collect(work, exported),
            .JoinBasis => {
                if (thread) |worker| worker.join();

                thread = null;

                try basis.result;
            },
            .PlanSerial => output.uniqueness = try Uniqueness.analyze(work.allocator, work.workspace, work.program.*, exported, output.basis, output.return_allocations, work.memo),
            .PlanConcurrent => output.uniqueness = try Uniqueness.analyzeConcurrent(work.allocator, work.workspace, work.program.*, exported, output.basis, output.return_allocations, work.memo),
            .AnalyzeFlags => output.entry_flags = try Analysis.Entry.analyze(work.workspace, work.program.*, .{
                .local = output.value.local,
                .pure = output.value.pure,
                .io = output.io,
                .process = output.process,
                .tasks = output.tasks,
            }),
            .PlanEntry => output.uniqueness.entry = try Uniqueness.analyzeEntry(work.allocator, work.workspace, work.program.*, output.basis),
        };
    }
    fn collect(work: Analysis.BasisBuild, exported: []const ir.FunctionId) Error!Analysis {
        const result = try facts.analyze(work.allocator, work.workspace, work.program.*, exported);

        return .{
            .value = result.value,
            .entry_flags = undefined,
            .io = result.io,
            .process = result.process,
            .tasks = result.tasks,
            .errors = result.errors,
            .return_allocations = result.return_allocations,
            .layout_types = result.layout_types,
            .identity_free = result.identity_free,
            .fresh_outputs = result.fresh_outputs,
            .constructed_outputs = result.constructed_outputs,
            .grows = result.grows,
            .uniqueness = undefined,
            .basis = work.source.basis(),
        };
    }
};
