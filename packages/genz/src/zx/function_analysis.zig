const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
pub const Uniqueness = @import("uniqueness/root.zig");
const Self = @This();
pub const LayoutType = std.meta.Elem(@FieldType(std.meta.Child(zx.facade.Operation(@import("generated_genz_analysis_facade"), "ExecuteLoopLayout", "execute_loop_layout").Input), "layouts"));

pub const Entry = struct {
    pub const Flags = std.meta.Child(zx.facade.Operation(@import("generated_genz_emit_facade"), "EntryFlags", "entry_flags").Output);

    pub const Functions = struct {
        self_function: ?ir.FunctionId = null,
        local: []const bool,
        pure: []const bool,
        io: []const bool,
        process: []const bool,
        tasks: []const bool,
    };
    pub fn analyze(workspace: std.mem.Allocator, program: ir.Program, functions: Functions) std.mem.Allocator.Error!Flags {
        _ = workspace;

        const generated = zx.facade.Operation(@import("generated_execution_genz_facade"), "AnalysisReentry", "analysis_reentry");
        const Input = std.meta.Child(generated.Input);
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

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
    self.entry_flags = try Entry.analyze(workspace, program, .{ .local = self.value.local, .pure = self.value.pure, .io = self.io, .process = self.process, .tasks = self.tasks });
    self.uniqueness.entry = try Uniqueness.analyzeEntry(allocator, workspace, program, self.basis);
}

pub fn hasValueEntry(self: Self) bool {
    return self.entry_flags.value;
}

pub fn hasStateEntry(self: Self, program: ir.Program) bool {
    const entry = zx.facade.Operation(@import("generated_genz_emit_facade"), "PublicEntryPolicy", "public_entry_policy");

    const input: std.meta.Child(entry.Input) = .{
        .tasks = self.entry_flags.tasks,
        .enabled = self.entry_flags.value,
        .type_only = program.type_only,
        .represented_input = self.value.state.represented(program.input_type) or self.value.state.inlineRows(program.input_type),
        .represented_output = self.value.state.represented(program.output_type),
        .output_kind = @fromBackingInt(@intCast(program.types.kinds[@backingInt(program.output_type)])),
    };

    var storage: [1024]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&storage);
    const policy = zx.columns.invoke(entry.executeValue, scratch.allocator(), &input) catch unreachable;

    return policy.state;
}

/// Whether the entry of `program` has `executeIn`: a body that starts tasks shares its allocator between threads, so
/// it runs in the arena `execute` lends alone.
pub fn hasAllocatorEntry(self: Self) bool {
    const entry = zx.facade.Operation(@import("generated_genz_emit_facade"), "PublicEntryBase", "public_entry_base");
    const input: std.meta.Child(entry.Input) = .{ .tasks = self.entry_flags.tasks };
    var storage: [1024]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&storage);
    const policy = zx.columns.invoke(entry.executeValue, scratch.allocator(), &input) catch unreachable;

    return policy.forward;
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
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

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
    const plan = schedule(source, concurrent);
    const thread = if (plan.basis == .Concurrent) std.Thread.spawn(.{}, BasisBuild.run, .{&building}) catch null else null;

    if (plan.basis != .Ready and thread == null) building.run();

    const facts = @import("function_analysis/generated.zig").analyze(allocator, workspace, program, exported);

    if (thread) |worker| worker.join();

    var value = try facts;

    try building.result;

    value.basis = source.basis();

    const ownership = if (plan.concurrent_ownership) &Uniqueness.analyzeConcurrent else &Uniqueness.analyze;
    value.uniqueness = try ownership(allocator, workspace, program, exported, value.basis, value.return_allocations, memo);

    return value;
}

const schedule_entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "AnalysisWorkflow", "analysis_workflow");
const Schedule = std.meta.Child(schedule_entry.Output);

fn schedule(source: Source, concurrent: bool) Schedule {
    var storage: [1024]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);
    const input: std.meta.Child(schedule_entry.Input) = .{ .build = source == .build, .concurrent = concurrent };

    return (zx.columns.invoke(schedule_entry.executeValue, fixed.allocator(), &input) catch unreachable).*;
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
