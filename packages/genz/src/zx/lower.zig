const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const Builder = @import("../builder.zig");
const ir = zx.ir;
const Self = @This();
pub const Error = std.mem.Allocator.Error;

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
pure_functions: []const bool = &.{},
/// The pure functions that compare no represented aggregates by identity, themselves or through their callees.
identity_free_functions: []const bool = &.{},
local_functions: []const bool = &.{},
fresh_outputs: []const bool = &.{},
constructed_outputs: []const bool = &.{},
value_output: bool = false,
public_value_output: bool = false,
thread_state: bool = false,
thread_return: bool = false,
borrow_input: bool = false,
allow_borrowed_pointer: bool = false,
stack_symbols: @import("members.zig") = .empty,
reference_storage: std.ArrayList(u64) = .empty,
projected_symbols: ?[]const bool = null,
input_aliases: ?[]const bool = null,
loop: ?*@import("iteration/execution/frame.zig") = null,
iteration_resources: ?*const @import("iteration_value/root.zig").Resources = null,
iteration_value: ?*@import("iteration_value/root.zig") = null,
loop_fields: ?*const @import("iteration.zig").Projection = null,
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
function_requests: *@FieldType(@typeInfo(@TypeOf(@import("generated_requests_facade").executeState)).@"fn".param_types[1].?, "state") = undefined,
comparisons: *std.ArrayList(ir.TypeId) = undefined,
task_declarations: *@import("auxiliary.zig") = undefined,
pub const StringAppendMatch = struct { template_expr: u32, field_index: u32, buf_slot: u32, first_non_empty: u32 };

pub const StringAppendLoop = struct {
    state_symbol: u32,
    buf_names: []const []const u8,
    init_names: []const []const u8,
    matches: []const StringAppendMatch,
    used: bool = false,
    parent: ?*const StringAppendLoop = null,
    pub fn findMatch(head: *StringAppendLoop, template_expr: u32) ?struct { active: *StringAppendLoop, entry: StringAppendMatch } {
        var cursor: ?*const StringAppendLoop = head;

        while (cursor) |item| : (cursor = item.parent) {
            for (item.matches) |entry| if (entry.template_expr == template_expr) return .{ .active = @constCast(item), .entry = entry };
        }

        return null;
    }
};

pub inline fn borrowFrame(frame: *anyopaque) *Self {
    return @ptrCast(@alignCast(frame));
}

fn isScalarWrapper(types: ir.TypeTable, id: ir.TypeId) bool {
    const child: ir.TypeId = switch (types.get(id)) {
        .object => |fields| if (fields.len == 1) fields.at(0).type_id else return false,
        .tuple => |items| if (items.len == 1) items.at(0) else return false,
        else => return false,
    };

    return switch (types.get(child)) {
        .scalar => |scalar| scalar != .void and scalar != .string,
        .enumeration => true,
        else => false,
    };
}

fn inputWordWidth(types: ir.TypeTable, id: ir.TypeId, depth: u8) u64 {
    if (depth >= 32) return 8;

    return switch (types.get(id)) {
        .scalar => |scalar| switch (scalar) {
            .void => 0,
            .string => 2,
            else => 1,
        },
        .optional => |inner| inputWordWidth(types, inner, depth + 1) + 1,
        .list => 3,
        .map, .set => 6,
        .object => |fields| blk: {
            var total: u64 = 1;

            for (0..fields.len) |i| {
                total += inputWordWidth(types, fields.at(i).type_id, depth + 1);

                if (total >= 8) break :blk 8;
            }

            break :blk total;
        },
        .tuple => |items| blk: {
            var total: u64 = 1;

            for (0..items.len) |i| {
                total += inputWordWidth(types, items.at(i), depth + 1);

                if (total >= 8) break :blk 8;
            }

            break :blk total;
        },
        .tagged_union => |union_val| blk: {
            var widest: u64 = 0;

            for (0..union_val.variants.len) |i| {
                const width = inputWordWidth(types, union_val.variants.at(i).type_id, depth + 1);

                if (width > widest) widest = width;
                if (widest >= 7) break :blk 8;
            }

            break :blk 1 + widest;
        },
        else => 1,
    };
}

pub fn shouldBorrowInput(self: *const Self, internal: bool) bool {
    if (!internal or self.thread_state or self.public_value_output) return false;

    const input_index = @backingInt(self.program.input_type);

    if (self.state_active and input_index < self.state_plan.borrowed.len and self.state_plan.borrowed[input_index]) return false;

    const input_type = self.program.input_type;

    return switch (self.program.types.get(input_type)) {
        .object, .tuple, .tagged_union => !isScalarWrapper(self.program.types, input_type) and inputWordWidth(self.program.types, input_type, 0) >= 8,
        else => false,
    };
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

pub fn hoistReferences(self: *Self, source: anytype) Error!void {
    return References.append(self, source);
}

const Probe = @import("expression_map.zig").Probe;

pub fn expr(self: *Self, id: ir.ExprId) Error!node.ExpressionId {
    const value = try evaluate(self, id, null);

    return @import("growth.zig").finish(self, id, value);
}

pub fn exprWithCache(self: *Self, id: ir.ExprId, probe: Probe) Error!node.ExpressionId {
    if (!probe.checked) return self.expr(id);

    const value = try evaluate(self, id, probe);

    return @import("growth.zig").finish(self, id, value);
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

pub fn construct(self: *Self, id: ir.TypeId, value: node.ExpressionId) Error!node.ExpressionId {
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "Construction", "construction");
    const publication = @import("construction/publication.zig");
    const Input = zx.facade.DerefOne(entry.Input);
    const Preparation = zx.facade.DerefField(Input, "preparation");
    const index = @backingInt(id);
    const Borrow = zx.facade.DerefField(Preparation, "borrow");
    const Functions = zx.facade.DerefField(Borrow, "functions");
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const program: *const ir.Program = &self.program;
    const types = ir.TypeTable.borrow(zx.facade.DerefField(Borrow, "types"), program.types);
    const functions = zx.columns.borrow(Functions, &program.functions);

    const borrow: Borrow = .{
        .types = zx.facade.ref(@FieldType(Borrow, "types"), &types),
        .functions = zx.facade.ref(@FieldType(Borrow, "functions"), &functions),
        .expressions = zx.columns.pointer(@FieldType(Borrow, "expressions"), &program.expressions),
        .stores = zx.columns.pointer(@FieldType(Borrow, "stores"), &program.stores),
        .contracts = zx.columns.borrow(@FieldType(Borrow, "contracts"), &program.contracts),
        .output_type = @backingInt(program.output_type),
        .function_limit = if (self.self_function) |function_id| @backingInt(function_id) else program.functions.count(),
        .iteration = self.iteration_value != null or self.loop_fields != null,
        .borrowed = self.state_plan.borrowed,
    };

    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const ast_cols = publication.borrowExpressionColumns(zx.facade.DerefField(Input, "ast"), self);

    const prep: Preparation = .{
        .frame = @ptrCast(self),
        .id = index,
        .active = self.state_active,
        .selected = self.state_plan.selected,
        .element_storage = self.state_plan.element_storage,
        .borrow = zx.facade.ref(@FieldType(Preparation, "borrow"), &borrow),
        .target = null,
    };

    const input: Input = .{
        .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
        .ast = zx.facade.ref(@FieldType(Input, "ast"), &ast_cols),
        .preparation = zx.facade.ref(@FieldType(Input, "preparation"), &prep),
        .value = @backingInt(value),
    };

    const root = entry.executeCanonical(buffered.allocator(), input) catch |err| return publication.failure(err);

    return @fromBackingInt(root);
}

pub fn fresh(self: *Self, prefix: []const u8) Error![]const u8 {
    self.serial += 1;

    return std.fmt.allocPrint(self.allocator, "{s}_{d}", .{ prefix, self.serial });
}

pub fn statements(self: *Self, values: ir.Block) Error!node.Block {
    if (values.len == 0) return .{};

    return @import("statements/traversal/host.zig").lower(self, values);
}

pub const References = struct {
    const Lower = Self;
    const payloads = @import("../node/import_payloads.zig");

    pub fn append(self: *Lower, source: anytype) Lower.Error!void {
        if (source.tags.len == 0) return;
        try self.reference_storage.ensureUnusedCapacity(self.allocator, 1);

        const entry = zx.facade.Operation(@import("generated_genz_emit_facade"), "AppendReferences", "append_references");
        const Input = @typeInfo(@TypeOf(entry.executeValue)).@"fn".param_types[1].?;
        const Payload = zx.facade.DerefField(Input, "payload");
        const target = &self.builder.nodes.statements;
        var binding: payloads.Binding(@TypeOf(target), zx.facade.DerefOne(@TypeOf(source)), .selected) = .{};
        const payload = binding.bind(Payload, &self.allocator, target, source, true, false);
        const input: Input = .{ .payload = zx.facade.ref(@FieldType(Input, "payload"), &payload) };
        var scratch_buf: [2048]u8 = undefined;
        var arena = std.heap.ArenaAllocator.init(self.allocator);

        defer arena.deinit();

        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());

        const result = entry.executeValue(fallback.allocator(), input) catch |err| {
            binding.rollback(&self.allocator);

            return switch (err) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
                else => unreachable,
            };
        };

        payloads.appendHeaders(target, source.tags, result.payload);

        switch (result.payload.check) {
            .Valid => self.reference_storage.appendAssumeCapacity(result.span),
            .Invalid => unreachable,
            .Exhausted => return error.OutOfMemory,
        }
    }
};
