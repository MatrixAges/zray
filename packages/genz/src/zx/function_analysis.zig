const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
pub const Uniqueness = @import("uniqueness/root.zig");
const Self = @This();
pub const LayoutType = std.meta.Elem(@FieldType(zx.facade.DerefField(zx.facade.DerefOne(zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerEntryDeclarations", "lower_entry_declarations").Input), "program"), "layout_types"));

pub const Entry = struct {
    pub const Flags = zx.facade.DerefOne(zx.facade.Operation(@import("generated_execution_genz_facade"), "AnalysisReentry", "analysis_reentry").Output);

    pub const Functions = struct {
        self_function: ?ir.FunctionId = null,
        local: []const bool,
        pure: []const bool,
        callee_allocates: ?[]const bool = null,
        io: []const bool,
        process: []const bool,
        tasks: []const bool,
        state_queries: @FieldType(@import("state_value/root.zig").Analysis, "queries"),
    };
    pub fn analyze(workspace: std.mem.Allocator, program: ir.Program, functions: Functions) Uniqueness.Error!Flags {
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
            .callee_allocates = functions.callee_allocates,
            .io = functions.io,
            .process = functions.process,
            .tasks = functions.tasks,
            .state_queries = zx.columns.slice(@typeInfo(@FieldType(Input, "state_queries")).optional.child, functions.state_queries),
        };

        const output = zx.columns.invoke(generated.executeValue, scratch.allocator(), &input) catch |err| return @import("render.zig").mapFacadeError(err);

        return zx.columns.view(Flags, output);
    }
};

pub const Summary = struct { pure: []const bool, local: []const bool, values: []const bool, state: @import("state_value/root.zig").Analysis };

value: Summary,
entry_flags: Entry.Flags,
io: []const bool,
process: []const bool,
/// Functions that start tasks, themselves or through their callees.
tasks: []const bool,
callee_allocates: []const bool = &.{},
callee_drop_safe: []const bool = &.{},
opaque_types: []const bool = &.{},
internal_functions: []const bool = &.{},
caller_entry_calls: []const bool = &.{},
caller_offsets: []const u32 = &.{},
caller_ids: []const u32 = &.{},
/// The errors each function raises, null where unknown.
errors: []const ?[]const []const u8 = &.{},
return_allocations: []const bool,
layout_types: []const LayoutType = &.{},
/// The pure functions that compare no represented aggregates by identity, themselves or through their callees.
identity_free: []const bool = &.{},
/// The functions whose output holds no part of their input.
fresh_outputs: []const bool = &.{},
constructed_outputs: []const bool = &.{},
heap_first: []const u32 = &.{},
heap_flags: []const bool = &.{},
grows: []const bool = &.{},
uniqueness: Uniqueness.Result,
basis: *const Uniqueness.Basis,
/// Replaces the entry plan for a body sharing the types and functions of the original analysis.
pub fn reentry(self: *Self, allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program) Uniqueness.Error!void {
    self.entry_flags = try Entry.analyze(workspace, program, .{ .local = self.value.local, .pure = self.value.pure, .callee_allocates = self.callee_allocates, .io = self.io, .process = self.process, .tasks = self.tasks, .state_queries = self.value.state.queries });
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

pub fn create(backing: std.mem.Allocator, program: ir.Program) Uniqueness.Error!Owned {
    return createRemembered(backing, program, &.{}, null);
}

/// Facts that also reuse and extend the body analyses `memo` remembers from earlier programs.
pub fn createRemembered(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, memo: ?*Uniqueness.Memo) Uniqueness.Error!Owned {
    return createWithConcurrency(backing, program, exported, memo, false);
}

/// `backing` and every allocator behind `memo` must be threadsafe; this call exclusively borrows `memo`.
pub fn createRememberedConcurrent(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, memo: ?*Uniqueness.Memo) Uniqueness.Error!Owned {
    return createWithConcurrency(backing, program, exported, memo, true);
}

fn createWithConcurrency(backing: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, memo: ?*Uniqueness.Memo, comptime concurrent: bool) Uniqueness.Error!Owned {
    var arena = std.heap.ArenaAllocator.init(backing);

    errdefer arena.deinit();

    const owned = arena.allocator();
    const basis = try owned.create(Uniqueness.Basis);
    const value = try analyzeFrom(owned, backing, program, exported, .{ .build = basis }, memo, concurrent, &arena);

    return .{ .arena = arena, .value = value };
}

pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Uniqueness.Basis, memo: ?*Uniqueness.Memo) Uniqueness.Error!Self {
    return analyzeFrom(allocator, workspace, program, exported, .{ .ready = basis }, memo, false, null);
}

/// All allocators must be threadsafe, including shared parents and those behind the exclusively borrowed `memo`.
pub fn analyzeConcurrent(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, basis: *const Uniqueness.Basis, memo: ?*Uniqueness.Memo) Uniqueness.Error!Self {
    return analyzeFrom(allocator, workspace, program, exported, .{ .ready = basis }, memo, true, null);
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

fn analyzeFrom(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId, source: Source, memo: ?*Uniqueness.Memo, comptime concurrent: bool, owned_arena: ?*std.heap.ArenaAllocator) Uniqueness.Error!Self {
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

    if (zx.profile.isEnabled()) profileBasis(&value, source.basis(), owned_arena);

    value.basis = source.basis();

    value.uniqueness = if (plan.concurrent_ownership)
        try Uniqueness.analyzeConcurrent(allocator, workspace, program, exported, value.basis, value.return_allocations, memo)

    else
        try Uniqueness.analyze(allocator, workspace, program, exported, value.basis, value.return_allocations, memo);

    zx.profile.mark("05c_uniqueness_done");

    return value;
}

fn nestedBytes(rows: anytype) usize {
    var bytes = std.mem.sliceAsBytes(rows).len;

    for (rows) |row| bytes += std.mem.sliceAsBytes(row).len;

    return bytes;
}

fn profileBasis(value: *const Self, basis: *const Uniqueness.Basis, owned_arena: ?*std.heap.ArenaAllocator) void {
    const flow, const slots = .{ &basis.flow, &basis.slots };
    const h, const th, const w, const r, const oh = .{ nestedBytes(flow.held), nestedBytes(flow.text_held), nestedBytes(flow.written), nestedBytes(flow.read), nestedBytes(flow.out_held) };
    const texts = slots.counts.len * @sizeOf(bool); // Retained per type, omitted by Slots.bindGenerated.
    const slot_bytes = nestedBytes(slots.offsets) + nestedBytes(slots.members) + std.mem.sliceAsBytes(slots.counts).len + texts + std.mem.sliceAsBytes(slots.unwrapped).len;
    const state = &value.value.state;
    var facts = std.mem.sliceAsBytes(value.errors).len;

    for (value.errors) |row| facts += if (row) |items| nestedBytes(items) else 0;

    inline for (.{
        value.layout_types, value.heap_first, value.heap_flags, value.grows, value.io, value.process, value.tasks,
        value.callee_allocates, value.callee_drop_safe, value.opaque_types, value.internal_functions, value.caller_entry_calls, value.caller_offsets, value.caller_ids, value.return_allocations,
        value.identity_free, value.fresh_outputs, value.constructed_outputs, value.value.pure, value.value.local, value.value.values,
        state.element_storage, state.state_elements, state.selected, state.borrowed, state.unboxed,
        state.val_aliases_abi, state.view_aliases_abi, state.keys, state.queries,
    }) |slice| facts += std.mem.sliceAsBytes(slice).len;

    const mb = 1024 * 1024;

    std.debug.print("[profile] 05b_detail flow={d}MB(h={d}/th={d}/w={d}/r={d}/oh={d}) slots={d}MB hash={d}MB facts={d}MB owned={d}MB\n", .{
        (h + th + w + r + oh) / mb, h / mb, th / mb, w / mb, r / mb, oh / mb, slot_bytes / mb, std.mem.sliceAsBytes(basis.contents).len / mb, facts / mb,
        if (owned_arena) |a| a.queryCapacity() / mb else 0,
    });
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
    result: Uniqueness.Error!void = {},
    pub fn run(self: *BasisBuild) void {
        self.result = switch (self.source) {
            .ready => {},
            .build => |basis| init(self, basis),
        };
    }

    fn init(self: *BasisBuild, basis: *Uniqueness.Basis) Uniqueness.Error!void {
        basis.* = try Uniqueness.Basis.create(self.allocator, self.workspace, self.program.*, self.memo);
    }
};
