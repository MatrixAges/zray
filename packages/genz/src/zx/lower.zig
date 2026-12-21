const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const Builder = @import("../builder.zig");
const ir = zx.ir;
const Self = @This();
pub const Error = std.mem.Allocator.Error || error{InternalOverflow};

allocator: std.mem.Allocator,
workspace: std.mem.Allocator,
expr_scratch: *zx.Arena,
program: ir.Program,
entry_flags: @import("function_analysis.zig").Entry.Flags,
self_function: ?ir.FunctionId = null,
builder: Builder,
types: []node.ExpressionId,
layouts: []node.ExpressionId,
abi_types: []node.ExpressionId = &.{},
abi_layouts: []node.ExpressionId = &.{},
state_types: []node.ExpressionId = &.{},
state_layouts: []node.ExpressionId = &.{},
view_types: []node.ExpressionId = &.{},
type_scratch: ?*@import("types.zig").TypeScratch = null,
state_plan: @import("state_value/analysis.zig"),
state_active: bool = false,
deferred_lists: bool = false,
state_symbols: @import("members.zig") = .empty,
names: [][]const u8 = &.{},
native_names: []const []const u8 = &.{},
used: []bool = &.{},
borrowed_symbols: []bool = &.{},
mutable_symbols: []bool = &.{},
loop_state_symbol: ?u32 = null,
loop_state_in_place: bool = false,
string_appends: ?*StringAppendLoop = null,
cache_reads: []u64 = &.{},
cache: @import("expression_map.zig").Map(ir.ExprId) = .empty,
iteration_spans: ?*@import("../node/blocks.zig").Sequence = null,
module_output: ?*@import("../node/blocks.zig").DeclarationSequence.Batch = null,
scoped_bindings: ?*[]const u32 = null,
plans: []const @import("uniqueness/root.zig").Plan = &.{},
plan: @import("uniqueness/root.zig").Plan = .{ .flags = &.{} },
placement: struct { scratch_sites: []const ?bool = &.{}, scratch_loops: []const u32 = &.{}, store_backed: []const bool = &.{}, ephemeral_getters: []const bool = &.{}, proven_bounds: []const bool = &.{}, used: u32 = 0 } = .{},

serial: usize = 0,
capture: ?struct { name: []const u8, label: []const u8, failure: node.ExpressionId } = null,

uses_allocator: bool = false,
allows_allocation: bool = false,
uses_io: bool = false,
uses_process: bool = false,
io_functions: []const bool = &.{},
process_functions: []const bool = &.{},
task_functions: []const bool,
value_functions: []const bool = &.{},
/// The errors each function raises, joined at calls instead of visiting the callee; null visits callees.
function_errors: ?[]const ?[]const []const u8 = null,
callee_allocates: []const bool = &.{},
opaque_types: []const bool = &.{},
pure_functions: []const bool = &.{},
/// The pure functions that compare no represented aggregates by identity, themselves or through their callees.
identity_free_functions: []const bool = &.{},
local_functions: []const bool = &.{},
fresh_outputs: []const bool = &.{},
constructed_outputs: []const bool = &.{},
heap_first: []const u32 = &.{},
heap_flags: []const bool = &.{},
value_output: bool = false,
public_value_output: bool = false,
abi_state: bool = false,
thread_state: bool = false,
thread_return: bool = false,
borrow_input: bool = false,
allow_borrowed_pointer: bool = false,
stack_symbols: @import("members.zig") = .empty,
reference_storage: std.ArrayList(u64) = .empty,
iteration_resources: ?*const @import("iteration_value/root.zig").Resources = null,
iteration_value: ?*@import("iteration_value/root.zig") = null,
loop_fields: ?*const @import("expressions/evaluate.zig").LoopProjection = null,
loop_capacities: ?*const LoopCapacities = null,
layout_types: []const @import("function_analysis.zig").LayoutType = &.{},
slot_counts: []const u32 = &.{},
growth_functions: []const bool = &.{},
may_grow: bool = true,
uses_context: bool = false,
uses_parallel: bool = false,
shared_types: bool = false,
pending_name: []const u8 = "zx_pending",
type_names: ?[]const []const u8 = null,
function_modules: ?[]const []const u8 = null,
local_regular_function: bool = false,
effective_store_mode: ?ir.StoreMode = null,
function_requests: *@FieldType(@typeInfo(@TypeOf(@import("generated_requests_facade").executeState)).@"fn".param_types[1].?, "state") = undefined,
comparisons: *std.ArrayList(ir.TypeId) = undefined,
task_declarations: *@import("auxiliary.zig") = undefined,
pub const LoopCapacityKind = @FieldType(std.meta.Elem(@FieldType(zx.facade.DerefOptionalField(zx.facade.DerefOne(zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerParallel", "lower_parallel").Input), "loop_capacities"), "entries")), "kind");

pub const LoopCapacityEntry = struct { operation: u32, source: u32, kind: LoopCapacityKind, minimum: ?u32 = null };
pub const LoopCapacities = struct { state_symbol: u32, type_id: u32, seed_name: ?[]const u8 = null, entries: []const LoopCapacityEntry };
pub const StringAppendMatch = struct { template_expr: u32, field_index: u32, buf_slot: u32, first_non_empty: u32 };

pub const StringAppendLoop = struct {
    state_symbol: u32,
    buf_names: []const []const u8,
    init_names: []const []const u8,
    matches: []const StringAppendMatch,
    used: bool = false,
    parent: ?*const StringAppendLoop = null,
};

pub inline fn borrowFrame(frame: *anyopaque) *Self {
    return @ptrCast(@alignCast(frame));
}

pub fn refreshEntry(self: *Self) Error!void {
    self.entry_flags = try @import("function_analysis.zig").Entry.analyze(self.workspace, self.program, .{ .local = self.local_functions, .pure = self.pure_functions, .io = self.io_functions, .process = self.process_functions, .tasks = self.task_functions, .self_function = self.self_function, .state_queries = self.state_plan.queries });
}

/// Select a function body while retaining the program's shared type and function tables.
pub fn selectFunction(self: *Self, id: ir.FunctionId) Error!void {
    @import("functions/scope.zig").installFunction(&self.program, @backingInt(id), .Function);
    self.self_function = id;

    try self.refreshEntry();
}

const ModuleDeclarations = @import("../node/stored.zig").Declarations;

pub fn declarations(self: *Self) Error!ModuleDeclarations {
    return @import("module/execution/frame.zig").lower(self);
}

const Probe = @import("expression_map.zig").Probe;

pub fn expr(self: *Self, id: ir.ExprId) Error!node.ExpressionId {
    const value = try evaluate(self, id, null);

    return @import("expressions/evaluate.zig").finishGrowth(self, id, value);
}

pub fn exprWithCache(self: *Self, id: ir.ExprId, probe: Probe) Error!node.ExpressionId {
    if (!probe.checked) return self.expr(id);

    const value = try evaluate(self, id, probe);

    return @import("expressions/evaluate.zig").finishGrowth(self, id, value);
}

inline fn evaluate(self: *Self, id: ir.ExprId, prior: ?Probe) Error!node.ExpressionId {
    if (self.iteration_value) |context| {
        return @import("expressions/evaluate.zig").lower(self, id, context, prior orelse .{});
    }

    return if (prior) |probe| regularWithCache(self, id, probe) else self.regular(id);
}

pub fn regular(self: *Self, id: ir.ExprId) Error!node.ExpressionId {
    return self.regularWithCache(id, .{});
}

pub fn regularWithCache(self: *Self, id: ir.ExprId, probe: Probe) Error!node.ExpressionId {
    if (self.cache.read(id, self.cache_reads, probe)) |value| return value;

    return lowerUncached(self, id);
}

fn lowerUncached(self: *Self, id: ir.ExprId) Error!node.ExpressionId {
    return @import("expressions/evaluate.zig").lower(self, id, null, .{});
}

/// The type expression of `id` in the current representation.
pub fn typeExpr(self: *Self, id: ir.TypeId) Error!node.ExpressionId {
    const types = if (self.state_active) self.state_types else self.types;

    return @import("types.zig").get(self, types, id);
}

/// The layout expression of `id` in the current representation.
pub fn layoutExpr(self: *Self, id: ir.TypeId) Error!node.ExpressionId {
    const layouts = if (self.state_active) self.state_layouts else self.layouts;

    return @import("types.zig").get(self, layouts, id);
}

pub fn scratchFor(self: *Self, id: ?ir.ExprId) ?bool {
    const sites = self.placement.scratch_sites;
    const site = if (id != null and sites.len != 0) sites[@backingInt(id.?)] else null;

    if (site) |iteration| self.placement.used |= if (iteration) 2 else 1;

    return site;
}
