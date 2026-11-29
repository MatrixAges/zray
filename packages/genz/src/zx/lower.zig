const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const Builder = @import("../builder.zig");
const projection_read = @import("access/projection/seed.zig");
const ir = zx.ir;
const Self = @This();
const generated = @import("genz_options").generated_analysis;
const blocks = @import("../node/blocks.zig");
pub const Error = std.mem.Allocator.Error;

const File = @This();

allocator: std.mem.Allocator,
workspace: std.mem.Allocator,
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
cache_reads: []u64 = &.{},
cache: @import("expression_map.zig").Map(ir.ExprId) = .empty,
plans: []const @import("uniqueness/root.zig").Plan = &.{},
plan: @import("uniqueness/root.zig").Plan = .{ .flags = &.{} },
serial: usize = 0,
capture: ?@import("capture/seed.zig").Boundary = null,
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
error_cache: ?@import("error_effects.zig").Cache = null,
pure_functions: []const bool = &.{},
/// The pure functions that compare no represented aggregates by identity, themselves or through their callees.
identity_free_functions: []const bool = &.{},
local_functions: []const bool = &.{},
fresh_outputs: []const bool = &.{},
constructed_outputs: []const bool = &.{},
value_output: bool = false,
public_value_output: bool = false,
stack_symbols: @import("members.zig") = .empty,
reference_storage: if (generated) std.ArrayList(u64) else std.ArrayList(node.Statement) = .empty,
projected_symbols: ?[]const bool = null,
input_aliases: ?[]const bool = null,
loop: ?*@import("iteration/execution/frame.zig") = null,
iteration_resources: ?*const @import("iteration_value/root.zig").Resources = null,
iteration_value: ?*@import("iteration_value/root.zig") = null,
loop_fields: ?*const @import("iteration/fields/root.zig") = null,
layout_types: []const @import("iteration_layout.zig").Generated.Type = &.{},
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
function_requests: *@import("functions/requests.zig") = undefined,
comparisons: *@import("collections/workflow.zig").Comparisons = undefined,
task_declarations: *@import("auxiliary.zig") = undefined,
pub fn recordEffects(self: *Self, effects: anytype) void {
    self.uses_allocator = self.uses_allocator or effects.allocation;
    self.uses_io = self.uses_io or effects.io;
    self.uses_process = self.uses_process or effects.process;
}

pub fn refreshEntry(self: *Self) Error!void {
    self.error_cache = null;
    self.entry_flags = try @import("function_analysis.zig").Entry.analyze(self.workspace, self.program, .{ .local = self.local_functions, .pure = self.pure_functions, .io = self.io_functions, .process = self.process_functions, .tasks = self.task_functions, .self_function = self.self_function });
}

/// Select a function body while retaining the program's shared type and function tables.
pub fn selectFunction(self: *Self, id: ir.FunctionId) Error!void {
    const index = @backingInt(id);

    if (generated) {
        @import("functions/scope.zig").installFunction(&self.program, index, .Function);
    } else {
        const selected = self.program.functions.at(index);

        self.program.symbols = selected.symbols;
        self.program.expressions = selected.expressions;
        self.program.body = selected.body;
        self.program.input_type = selected.input_type;
        self.program.output_type = selected.output_type;
        self.program.stores = selected.stores;
        self.program.store_mode = selected.store_mode;
        self.program.contracts = selected.contracts;
    }

    self.self_function = id;

    try self.refreshEntry();
    try @import("error_effects.zig").forFunction(self, id);
}

const ModuleDeclarations = @import("../node/stored.zig").Declarations;

pub fn declarations(self: *Self) Error!ModuleDeclarations {
    return @import("module/execution/frame.zig").lower(self);
}

pub fn functionValue(self: *Self, name: []const u8) Error!node.Declaration {
    return @import("functions/body.zig").Value.lower(self, name, false);
}

pub fn valuePrototype(self: *Self, name: []const u8) Error!node.Function {
    return (try @import("functions/body.zig").Value.lower(self, name, true)).function;
}

pub fn function(self: *Self, name: []const u8, exported: bool) Error!node.Declaration {
    @import("functions/context.zig").reset(self, .Body);

    if (generated) return @import("functions/body.zig").lower(self, name, exported);

    const errors = try @import("error_effects.zig").program(self);
    const needs_io = self.entry_flags.io;
    const needs_process = self.entry_flags.process;

    try @import("functions/context.zig").prepare(self, errors);

    const body = try self.statements(self.program.body.block());
    const preconditions = try @import("contracts/seed.zig").lower(self);
    const has_stores = self.program.stores.count() != 0;
    const stores = @import("store/transaction_seed.zig");
    const prelude = try @import("functions/body.zig").Prelude.emit(self, .{ .exported = exported, .io = needs_io, .process = needs_process });
    const pending = if (has_stores) try stores.initialBlock(self) else node.Block{};
    const references = try self.referenceBlock();
    const commit = if (has_stores) try stores.finish(self) else node.Block{};
    var declaration = try self.prototypeWithErrors(name, exported, errors);

    declaration.body = try blocks.join(
        self.allocator,
        self.builder.nodes,
        &.{ prelude.start, pending.start, references.start, preconditions.start, body.start, commit.start },
        &.{ prelude.len, pending.len, references.len, preconditions.len, body.len, commit.len },
    );

    return .{ .function = declaration };
}

pub fn hoistReferences(self: *Self, source: anytype) Error!void {
    return References.append(self, source);
}

pub fn referenceBatches(self: *const Self) usize {
    return self.reference_storage.items.len;
}

pub fn referenceBlock(self: *const Self) Error!node.Block {
    if (!generated) return self.builder.statements(self.reference_storage.items);

    return blocks.joinStatementSpans(self.allocator, self.builder.nodes, self.reference_storage.items, false);
}

pub fn prototype(self: *Self, name: []const u8, exported: bool) Error!node.Function {
    const errors = try @import("error_effects.zig").program(self);

    return self.prototypeWithErrors(name, exported, errors);
}

fn prototypeWithErrors(self: *Self, name: []const u8, exported: bool, errors: ?[]const []const u8) Error!node.Function {
    return @import("functions/body.zig").prototype(self, name, exported, errors);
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
        if (generated) return @import("iteration_value/root.zig").Evaluation.lower(context, id, prior orelse .{});
        if (try @import("iteration_value/evaluation_seed.zig").lower(context, id)) |value| return value;
    }

    return if (prior) |probe| regularWithCache(self, id, probe) else self.regular(id);
}

pub fn regular(self: *Self, id: ir.ExprId) Error!node.ExpressionId {
    if (self.cache.read(id, self.cache_reads)) |cached| return cached;

    return lowerUncached(self, id);
}

pub fn regularWithCache(self: *Self, id: ir.ExprId, probe: Probe) Error!node.ExpressionId {
    if (!probe.checked) return self.regular(id);

    if (probe.value) |value| {
        @TypeOf(self.cache).countRead(id, self.cache_reads);

        return @fromBackingInt(value);
    }

    return lowerUncached(self, id);
}

fn lowerUncached(self: *Self, id: ir.ExprId) Error!node.ExpressionId {
    if (generated) return @import("expressions/evaluate.zig").regular(self, id);

    const value = self.program.expression(id);
    const value_type = try self.typeExpr(value.type_id);

    return switch (value.value) {
        .task => @import("tasks/root_seed.zig").start(self, id, false),
        .await_task => |child| @import("tasks/root_seed.zig").wait(self, child),
        .cancel_task => |child| @import("tasks/root_seed.zig").cancel(self, child),
        .parallel => |branches| @import("tasks/root_seed.zig").parallel(self, value.type_id, branches),
        .capture => |child| @import("capture/seed.zig").lower(self, value.type_id, child),
        .optional_value => |child| self.builder.expression(.{ .optional_unwrap = try self.expr(child) }),
        .integer, .negative_integer, .float, .boolean, .string, .unit, .none, .enum_value, .error_value => @import("literals/seed.zig").lower(self, value, value_type),
        .some => |child| self.cast(value_type, try self.expr(child)),
        .store_get => |slot| @import("access/store_seed.zig").lower(self, slot, value.type_id),
        .reference => |symbol| @import("access/reference_seed.zig").lower(self, symbol, value.type_id),
        .field => |item| projection_read.field(self, value.type_id, item, false),
        .tuple_field => |item| projection_read.tuple(self, value.type_id, item, false),
        .index => |item| projection_read.index(self, value.type_id, item.target, item.index, false),
        .length => |child| projection_read.length(self, child, value_type, false),
        .unary => |unary| self.builder.expression(.{ .unary = .{ .operator = if (unary.operator == .not) .not else .negate, .operand = try self.expr(unary.operand) } }),
        .binary => |operation| self.binary(operation),
        .match_expr => |selection| @import("expressions/evaluate.zig").lowerMatch(self, selection, false),
        .conditional => |conditional| Conditional.lower(self, conditional),
        .object => |object| @import("aggregate.zig").object(self, id, object),
        .list, .tuple, .template => |items| @import("aggregate/binding_seed.zig").sequence(self, value, items, false),
        .list_operation => @import("collections_seed.zig").lower(self, id, null, false),
        .transform => |transform| @import("transform.zig").lower(self, id, transform),
        .scope => |scope| @import("scope.zig").lower(self, scope),
        .iteration => |iteration| @import("iteration.zig").lower(self, id, iteration),
        .list_update => @import("list_update_seed.zig").lower(self, id),
        .call => |invocation| @import("regular_call/seed.zig").lower(self, invocation),
    };
}

pub fn functionReference(self: *Self, id: ir.FunctionId) Error!node.ExpressionId {
    return self.requestFunction(id, .regular);
}

pub fn requestFunction(self: *Self, id: ir.FunctionId, variant: @import("functions/requests.zig").Variant) Error!node.ExpressionId {
    if (@import("genz_options").generated_analysis) return @import("functions/requests.zig").lowerReference(self, id, variant);

    if (self.function_modules) |modules| {
        const member = variant.member();

        if (id == self.self_function and (variant == .value or self.local_regular_function)) {
            return self.builder.identifier(member);
        }

        return self.field(try self.builtin(.import, &.{try self.builder.string(modules[@backingInt(id)])}), member);
    }

    try self.function_requests.add(self.allocator, id, variant);

    return self.builder.identifier(try variant.name(self.allocator, id));
}

pub fn binary(self: *Self, value: @FieldType(@FieldType(ir.ExpressionRow, "value"), "binary")) Error!node.ExpressionId {
    if (generated) return @import("expressions/evaluate.zig").binary(self, value);

    return @import("operators/seed.zig").binary(self, value);
}

/// The type expression of `id` in the current representation.
pub fn typeExpr(self: *Self, id: ir.TypeId) Error!node.ExpressionId {
    const types = if (generated and self.state_active) self.state_types else self.types;

    return @import("types.zig").get(self, types, id);
}

/// The layout expression of `id` in the current representation.
pub fn layoutExpr(self: *Self, id: ir.TypeId) Error!node.ExpressionId {
    const layouts = if (generated and self.state_active) self.state_layouts else self.layouts;

    return @import("types.zig").get(self, layouts, id);
}

pub fn field(self: *Self, target: node.ExpressionId, name: []const u8) Error!node.ExpressionId {
    if (!generated) return self.builder.expression(.{ .field = .{ .target = target, .name = name } });

    return self.publishExpression(@import("generated_field_access"), &.{ .target = @backingInt(target), .name = name });
}

pub fn dereference(self: *Self, value: node.ExpressionId) Error!node.ExpressionId {
    if (!generated) return self.builder.expression(.{ .dereference = value });

    return self.publishExpression(@import("generated_dereference_access"), &.{ .value = @backingInt(value) });
}

pub fn call(self: *Self, callee: node.ExpressionId, arguments: []const node.ExpressionId, fallible: bool) Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("invocation/seed.zig").call(self, callee, arguments, fallible);

    const view = @import("../node/view.zig");
    const entry = @import("generated_invocation_call");
    const Input = std.meta.Child(entry.Input);
    const Expressions = std.meta.Child(@FieldType(Input, "expressions"));
    const Capture = std.meta.Child(@typeInfo(@FieldType(Input, "capture")).optional.child);
    const rows = &self.builder.nodes.expressions;

    const expressions: Expressions = .{
        .tags = view.slice(@FieldType(Expressions, "tags"), rows.tags.items),
        .offsets = rows.offsets.items,
        .identifier = rows.payloads.identifier.values.items,
        .field_target = view.slice(@FieldType(Expressions, "field_target"), rows.payloads.field.fields.target.values.items),
    };

    const owned = try self.allocator.dupe(node.ExpressionId, arguments);
    var capture: Capture = undefined;

    const input: Input = .{
        .expressions = &expressions,
        .callee = @backingInt(callee),
        .arguments = view.slice(@FieldType(Input, "arguments"), owned),
        .expression_base = @intCast(rows.tags.items.len),
        .fallible = fallible,
        .capture = if (self.capture) |boundary| captured: {
            capture = .{ .name = boundary.name, .label = boundary.label, .failure = @backingInt(boundary.failure) };

            break :captured &capture;
        } else null,
    };

    return self.publishExpression(entry, &input);
}

pub fn builtin(self: *Self, name: @FieldType(@FieldType(node.Expression, "builtin"), "name"), arguments: []const node.ExpressionId) Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("invocation/seed.zig").builtin(self, name, arguments);

    const entry = @import("generated_invocation_builtin");
    const Input = std.meta.Child(entry.Input);
    const view = @import("../node/view.zig");

    comptime view.compatible(@TypeOf(name), @FieldType(Input, "name"));

    const owned = try self.allocator.dupe(node.ExpressionId, arguments);

    return self.publishExpression(entry, &.{
        .name = @fromBackingInt(@backingInt(name)),
        .arguments = view.slice(@FieldType(Input, "arguments"), owned),
    });
}

fn publishExpression(self: *Self, comptime entry: type, input: entry.Input) Error!node.ExpressionId {
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.FixedBufferAllocator.init(&buffer);
    const output = zx.columns.invoke(entry.executeValue, memory.allocator(), input) catch |err| return @import("construction/publication.zig").failure(err);
    const Output = std.meta.Child(entry.Output);
    const composite = @hasField(Output, "nodes");

    if (comptime composite) {
        if (!output.valid) return error.OutOfMemory;
    }

    const Rows = if (composite) std.meta.Child(@FieldType(Output, "nodes")) else Output;
    const rows = zx.columns.view(Rows, if (composite) output.nodes else output);
    const table = &self.builder.nodes.expressions;
    const root = if (composite) output.root else table.tags.items.len;

    @import("../node/import_payloads.zig").Dense.appendBorrowed(self.allocator, table, &rows) catch |err| return @import("construction/publication.zig").failure(err);

    if (comptime composite) self.uses_allocator = self.uses_allocator or output.uses_allocator;

    return @fromBackingInt(@intCast(root));
}

pub fn cast(self: *Self, type_expr: node.ExpressionId, value: node.ExpressionId) Error!node.ExpressionId {
    return self.builtin(.as, &.{ type_expr, value });
}

pub fn construct(self: *Self, type_id: ir.TypeId, value: node.ExpressionId) Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("construction_seed.zig").construct(self, type_id, value);

    return constructWithLayout(self, type_id, value, null);
}

pub fn constructWithLayout(self: *Self, id: ir.TypeId, value: node.ExpressionId, layout: ?node.ExpressionId) Error!node.ExpressionId {
    const entry = ConstructionSnapshot.entry;
    const publication = @import("construction/publication.zig");
    const Input = std.meta.Child(entry.Input);
    const Preparation = std.meta.Child(@FieldType(Input, "preparation"));
    const index = @backingInt(id);
    const selected = self.state_active and self.state_plan.selected[index];
    const target = if (layout) |item| @backingInt(item) else null;
    const Borrow = std.meta.Child(@FieldType(Preparation, "borrow"));
    const Functions = std.meta.Child(@FieldType(Borrow, "functions"));
    const program: *const ir.Program = &self.program;
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Borrow, "types")), program.types);
    const nodes = self.builder.nodes;

    const functions: Functions = .{
        .output_types = program.functions.output_types,
        .native_modules = program.functions.native_modules,
        .expressions = zx.columns.slice(@FieldType(Functions, "expressions"), program.functions.expressions),
        .stores = zx.columns.slice(@FieldType(Functions, "stores"), program.functions.stores),
        .contracts = zx.columns.slice(@FieldType(Functions, "contracts"), program.functions.contracts),
    };

    const borrow: Borrow = .{
        .types = &types,
        .functions = &functions,
        .expressions = zx.columns.pointer(@FieldType(Borrow, "expressions"), &program.expressions),
        .stores = zx.columns.pointer(@FieldType(Borrow, "stores"), &program.stores),
        .contracts = zx.columns.pointer(@FieldType(Borrow, "contracts"), &program.contracts),
        .output_type = @backingInt(program.output_type),
        .function_limit = if (self.self_function) |function_id| @backingInt(function_id) else program.functions.count(),
        .value_kind = zx.columns.view(@FieldType(Borrow, "value_kind"), nodes.expressions.tags.items[@backingInt(value)]),
        .iteration = self.iteration_value != null or self.loop_fields != null,
        .referenced = self.state_plan.referenced(id),
    };

    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const kind = program.typeOf(id);

    const input: Input = .{
        .writer = @ptrCast(&writer),
        .preparation = &.{
            .frame = @ptrCast(self),
            .id = index,
            .active = self.state_active,
            .selected = selected,
            .borrow = &borrow,
            .target = target,
        },
        .value = @backingInt(value),
        .is_tuple = kind == .tuple,
        .arity = if (kind == .tuple) kind.tuple.len else 0,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var state: ConstructionSnapshot.State = &ConstructionSnapshot.initial;

    var host: ConstructionSnapshot = .{
        .lowering = self,
        .store_0 = &state,
        .before = ConstructionSnapshot.positions(self),
    };

    const root = entry.executeIn(buffered.allocator(), &input, &host) catch |err| return publication.failure(err);

    return @fromBackingInt(root);
}

const ConstructionSnapshot = struct {
    const entry = @import("generated_construction");
    const State = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
    const Snapshot = std.meta.Child(State);
    const Ast = std.meta.Child(@FieldType(Snapshot, "ast"));
    const Positions = struct { serial: usize, declarations: usize, statements: usize, references: usize };

    const initial: Snapshot = .{
        .requested = false,
        .ast = &.{
            .tags = &.{},
            .offsets = &.{},
            .tuple = &.{},
            .conditional_condition = &.{},
            .conditional_yes = &.{},
            .conditional_no = &.{},
            .conditional_capture = &.{},
            .conditional_error_capture = &.{},
        },
    };
    lowering: *Self,
    store_0: *State,
    before: Positions,
    ast: Ast = undefined,
    snapshot: Snapshot = undefined,
    fn positions(lowering: *const Self) Positions {
        return .{
            .serial = lowering.serial,
            .declarations = lowering.task_declarations.count(),
            .statements = lowering.builder.nodes.statements.tags.items.len,
            .references = lowering.referenceBatches(),
        };
    }
    pub fn commit(self: *@This(), pending: anytype) Error!void {
        const request = pending.store_0 orelse return;

        std.debug.assert(request.requested);
        std.debug.assert(std.meta.eql(self.before, positions(self.lowering)));

        // Type materialization can grow the expression columns before this snapshot.
        self.ast = @import("construction/publication.zig").borrowExpressionColumns(Ast, self.lowering);
        self.snapshot = .{ .ast = &self.ast, .requested = false };
        self.store_0.* = &self.snapshot;
    }
};

pub fn fresh(self: *Self, prefix: []const u8) Error![]const u8 {
    if (!@import("genz_options").generated_analysis) {
        self.serial += 1;

        return std.fmt.allocPrint(self.allocator, "{s}_{d}", .{ prefix, self.serial });
    }

    const entry = @import("generated_fresh_name_suffix");
    var memory = std.heap.FixedBufferAllocator.init(&.{});
    const output = entry.executeValue(memory.allocator(), self.serial) catch unreachable;

    const words = [_]u64{
        std.mem.nativeToLittle(u64, output.first),
        std.mem.nativeToLittle(u64, output.middle),
        std.mem.nativeToLittle(u64, output.last),
    };

    const suffix = std.mem.asBytes(&words)[0..@intCast(output.length)];
    const name = try std.mem.concat(self.allocator, u8, &.{ prefix, suffix });

    self.serial = @intCast(output.serial);

    return name;
}

pub fn statements(self: *Self, values: ir.Block) Error!node.Block {
    if (values.len == 0) return .{};
    if (!@import("genz_options").generated_analysis) return @import("statements/seed.zig").lower(self, values);

    return @import("statements/traversal/host.zig").lower(self, values);
}

pub fn transaction(self: *const Self) bool {
    return @import("store/transaction_seed.zig").active(self);
}

pub const References = struct {
    const Lower = File;
    const payloads = @import("../node/import_payloads.zig");

    pub fn append(self: *Lower, source: anytype) Lower.Error!void {
        if (source.tags.len == 0) return;
        try self.reference_storage.ensureUnusedCapacity(self.allocator, 1);

        const entry = @import("generated_append_references");
        const Input = @typeInfo(@TypeOf(entry.executeValue)).@"fn".param_types[1].?;
        const Payload = @FieldType(Input, "payload");
        const target = &self.builder.nodes.statements;
        var binding: payloads.Binding(@TypeOf(target), std.meta.Child(@TypeOf(source)), .selected) = .{};
        const payload = binding.bind(Payload, &self.allocator, target, source, true, false);
        const input: Input = .{ .payload = payload };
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

pub const Conditional = struct {
    const Lower = File;
    const Operation = @FieldType(@FieldType(ir.ExpressionRow, "value"), "conditional");

    pub fn lower(self: *Lower, value: Operation) Lower.Error!node.ExpressionId {
        return Conditional.construct(self, try self.expr(value.condition), try self.expr(value.yes), try self.expr(value.no));
    }
    pub fn construct(self: *Lower, condition: node.ExpressionId, yes: node.ExpressionId, no: node.ExpressionId) Lower.Error!node.ExpressionId {
        return self.builder.expression(.{ .conditional = .{ .condition = condition, .yes = yes, .no = no } });
    }
};
