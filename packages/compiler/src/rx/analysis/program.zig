const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const ir = zx.ir;
const Module = @import("module.zig");
const Statements = @import("program/statements.zig");
pub const scratch_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;

pub const CaptureParameters = struct {
    names: []const []const u8,
    positions: []const u32,
    types: []const ir.TypeId,
};

pub const Options = struct {
    owner: []const u8,
    types: ir.TypeTable,
    input_type: ir.TypeId,
    output_type: ir.TypeId,
    captures: ?CaptureParameters = null,
    calls: []const Module.Call,
    native_modules: ir.NativeModuleTable,
    shared_functions: ir.FunctionTable,
    store_initializers: []const @import("frontend").project.compiled.StoreInitializer = &.{},
    flow: *const Flow,
    retain_metadata: bool = false,
    split_functions: bool = false,
};

pub const Result = struct {
    program: ir.Program,
    function_suffix: ir.FunctionTable,
    store_initializers: []const @import("frontend").project.compiled.StoreInitializer,
};

pub fn lower(allocator: std.mem.Allocator, contract: Options) Builder.Error!Result {
    var builder = Builder{ .allocator = allocator, .types = contract.types, .native_modules = contract.native_modules, .base_functions = contract.shared_functions };

    defer builder.linking_scratch.deinit();
    defer builder.store_initializers.deinit();

    try builder.mergeInitializers(contract.store_initializers, .{ .count = contract.shared_functions.count() });

    builder.checked_initializers = contract.store_initializers;

    const body = try lowerBody(&builder, contract);
    const suffix = builder.functions.view();

    const functions = if (contract.split_functions)
        builder.base_functions
    else
        try @import("frontend").project.artifact.function_table.join(allocator, builder.base_functions, suffix);

    return .{ .store_initializers = builder.store_initializers.rows.items, .function_suffix = if (contract.split_functions) suffix else .{}, .program = .{
        .file_name = try allocator.dupe(u8, contract.owner),
        .types = contract.types,
        .symbols = builder.symbols.view(),
        .expressions = builder.expressions.view(),
        .input_type = contract.input_type,
        .output_type = contract.output_type,
        .body = body,
        .functions = functions,
        .stores = builder.stores.view(),
        .store_mode = .orchestration,
        .native_modules = contract.native_modules,
    } };
}

fn lowerBody(builder: *Builder, contract: Options) Builder.Error!ir.ControlBody {
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(scratch_backing);
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const temporary = scratch.allocator();
    const layout = try planControl(temporary, contract);
    const start = zx.Span{ .start = 0, .end = 0 };

    if (layout.capture) |capture| {
        try publishCapture(builder, capture);
    } else {
        const input = try builder.symbol("$in", contract.input_type, start);

        if (@backingInt(contract.input_type) != @backingInt(ir.Scalar.void)) try builder.bindings.append(builder.allocator, input);
    }

    const statements = Statements{ .builder = builder, .flow = contract.flow, .calls = contract.calls, .retain_metadata = contract.retain_metadata };

    return statements.lower(temporary, layout, @intCast(contract.flow.units.len - 1));
}

fn planControl(allocator: std.mem.Allocator, contract: Options) Builder.Error!zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxControlLayout", "rx_control_layout").ValueOutput {
    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxControlLayout", "rx_control_layout");
    const shape = contract.flow;
    const Input = rule.ValueInput;
    const ShapeField = @FieldType(Input, "shape");
    const Shape = zx.facade.DerefOne(ShapeField);
    const StepsField = @FieldType(Shape, "steps");
    const Steps = zx.facade.DerefOne(StepsField);
    const UnitsField = @FieldType(Shape, "units");
    const CallsField = @FieldType(Shape, "calls");
    const CaptureOptChild = @typeInfo(@FieldType(Input, "capture")).optional.child;

    const steps_val: Steps = .{
        .kinds = zx.columns.slice(@FieldType(Steps, "kinds"), @as([]const Flow.Kind, shape.steps.items(.kind))),
        .outputs = zx.columns.slice(@FieldType(Steps, "outputs"), @as([]const Flow.Publish, shape.steps.items(.output))),
        .firsts = shape.steps.items(.first),
        .counts = shape.steps.items(.count),
        .exhaustive = shape.steps.items(.exhaustive),
    };

    const units_val: zx.facade.DerefOne(UnitsField) = .{ .firsts = shape.units.items(.first), .counts = shape.units.items(.count), .blocks = shape.units.items(.block) };
    const calls_val: zx.facade.DerefOne(CallsField) = .{ .getters = shape.calls.items(.getters), .publishes = shape.calls.items(.publishes) };

    const shape_val: Shape = .{
        .steps = rx.ptrOrVal(StepsField, &steps_val),
        .units = rx.ptrOrVal(UnitsField, &units_val),
        .cases = shape.cases.items(.body),
        .calls = rx.ptrOrVal(CallsField, &calls_val),
    };

    const capture_val: zx.facade.DerefOne(CaptureOptChild) = if (contract.captures) |captures| .{
        .types = zx.columns.storage.view([]const u32, captures.types),
        .source = captures.names,
        .positions = captures.positions,
        .input_type = @backingInt(contract.input_type),
    } else undefined;

    const planned = rule.executeCanonical(allocator, .{
        .shape = rx.ptrOrVal(ShapeField, &shape_val),
        .capture = if (contract.captures != null) rx.ptrOrVal(CaptureOptChild, &capture_val) else null,
        .void_output = @backingInt(contract.output_type) == @backingInt(ir.Scalar.void),
    }) catch |err| switch (@as(anyerror, err)) {
        error.IndexOutOfBounds => return error.InvalidModule,
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    return switch (planned.status) {
        .Ready => planned,
        .Unreachable => error.UnreachableFlow,
        .Incomplete => error.IncompleteFlow,
        .Overflow => error.OutOfMemory,
    };
}

fn publishCapture(builder: *Builder, plan: anytype) Builder.Error!void {
    const allocator = builder.allocator;

    errdefer {
        for (builder.symbols.names.items) |name| allocator.free(name);

        builder.symbols.deinit(allocator);
        builder.expressions.deinit(allocator);
        builder.bindings.deinit(allocator);
    }

    try builder.symbols.appendFresh(allocator, zx.columns.view(ir.SymbolTable, plan.symbols), 0, false);

    const plan_exprs = if (comptime @typeInfo(@TypeOf(plan.expressions)) == .pointer) plan.expressions.* else plan.expressions;

    inline for (@typeInfo(ir.ExpressionStorage).@"struct".field_names) |name| {
        if (comptime @hasField(@TypeOf(plan_exprs), name)) {
            const column = &@field(builder.expressions, name);

            try column.appendSlice(allocator, zx.columns.slice([]const std.meta.Elem(@TypeOf(column.items)), @field(plan_exprs, name)));
        }
    }

    try builder.bindings.ensureUnusedCapacity(allocator, plan.control.constant_symbols.len);

    builder.bindings.appendSliceAssumeCapacity(@ptrCast(plan.control.constant_symbols));
}

pub const Flow = struct {
    const FlowRows = @This();
    pub const Kind = enum { Call, Parallel, Return, Task, Selection };
    pub const Publish = enum { None, Evaluate, Constant };
    pub const Step = struct {
        kind: Kind,
        output: Publish = .None,
        first: u32 = 0,
        count: u32 = 0,
        exhaustive: bool = false,
        value: ?*const ir.Program = null,
        name: ?[]const u8 = null,
    };
    pub const Case = struct { body: u32, value: ?*const ir.Program };
    pub const Call = struct { getters: u32, publishes: bool };
    const Unit = struct { first: u32, count: u32, block: bool };

    steps: std.MultiArrayList(Step) = .{},
    units: std.MultiArrayList(Unit) = .{},
    cases: std.MultiArrayList(Case) = .{},
    calls: std.MultiArrayList(Call) = .{},
    pub fn reserveSteps(self: *FlowRows, allocator: std.mem.Allocator, count: u32) std.mem.Allocator.Error!u32 {
        const first = try index(self.steps.len);
        const end = std.math.add(u32, first, count) catch return error.OutOfMemory;

        try self.steps.resize(allocator, end);

        return first;
    }
    pub fn reserveCases(self: *FlowRows, allocator: std.mem.Allocator, count: u32) std.mem.Allocator.Error!u32 {
        const first = try index(self.cases.len);
        const end = std.math.add(u32, first, count) catch return error.OutOfMemory;

        try self.cases.resize(allocator, end);

        return first;
    }
    /// Child units are published before their enclosing unit so layout can read their summaries in one pass.
    pub fn unit(self: *FlowRows, allocator: std.mem.Allocator, first: u32, count: u32, block: bool) std.mem.Allocator.Error!u32 {
        const id = try index(self.units.len);

        if (id == std.math.maxInt(u32)) return error.OutOfMemory;
        try self.units.append(allocator, .{ .first = first, .count = count, .block = block });

        return id;
    }
    pub fn index(value: usize) std.mem.Allocator.Error!u32 {
        return std.math.cast(u32, value) orelse error.OutOfMemory;
    }
};

pub const Builder = struct {
    const Self = @This();
    const Registry = @import("frontend").project.compiled.InitializerRegistry;
    pub const InitializerRange = Registry.Range;
    const StoreInitializer = @import("frontend").project.compiled.StoreInitializer;
    pub const Error = std.mem.Allocator.Error || error{ InvalidModule, UnreachableFlow, IncompleteFlow };

    allocator: std.mem.Allocator,
    types: ir.TypeTable,
    native_modules: ir.NativeModuleTable,
    symbols: ir.SymbolStorage = .{},
    expressions: ir.ExpressionStorage = .{},
    functions: ir.FunctionStorage = .{},
    base_functions: ir.FunctionTable = .{},
    store_initializers: Registry = .{},
    checked_initializers: []const StoreInitializer = &.{},
    stores: ir.StoreStorage = .{},
    bindings: std.ArrayList(ir.SymbolId) = .empty,
    linking_scratch: std.heap.ArenaAllocator = .init(scratch_backing),
    pub fn symbol(self: *Self, name: []const u8, type_id: ir.TypeId, span: zx.Span) std.mem.Allocator.Error!ir.SymbolId {
        const id: ir.SymbolId = @fromBackingInt(@intCast(self.symbols.count()));

        try self.symbols.append(self.allocator, .{ .name = try self.allocator.dupe(u8, name), .type_id = type_id, .span = span });

        return id;
    }
    pub fn seedExpression(self: *Self, value: ir.Expression) std.mem.Allocator.Error!ir.ExprId {
        const id: ir.ExprId = @fromBackingInt(@intCast(self.expressions.count()));
        _ = try self.expressions.append(self.allocator, value);

        return id;
    }
    pub fn expressionSpan(self: *const Self, id: ir.ExprId) zx.Span {
        const index = @as(usize, @backingInt(id)) * 2;

        return .{ .start = @intCast(self.expressions.spans.items[index]), .end = @intCast(self.expressions.spans.items[index + 1]) };
    }

    pub fn expressionType(self: *const Self, id: ir.ExprId) ir.TypeId {
        return @fromBackingInt(self.expressions.types.items[@backingInt(id)]);
    }

    pub fn linkFailure(err: anyerror) Error {
        return if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidModule;
    }

    pub fn mergeInitializers(self: *Self, values: []const StoreInitializer, range: Registry.Range) Error!void {
        self.store_initializers.merge(self.allocator, values, range, &.{ .prefix = &self.base_functions, .local = &self.functions }, false) catch |err| return linkFailure(err);
    }
};

pub const StoreBindings = struct {
    const Binding = @import("store.zig").Binding;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxProgramStoreBind", "rx_program_store_bind");
    const Input = rule.ValueInput;
    const RegisteredField = @FieldType(Input, "registered");
    const SourceField = @FieldType(Input, "source");
    const Source = zx.facade.DerefOne(SourceField);
    const SlotsField = @FieldType(Source, "slots");
    const Slots = zx.facade.DerefOne(SlotsField);
    const GettersOptChild = @typeInfo(@FieldType(Source, "getters")).optional.child;
    const Getters = zx.facade.DerefOne(GettersOptChild);
    const GetterInputOptChild = @typeInfo(@FieldType(Input, "getters")).optional.child;
    const GetterInput = zx.facade.DerefOne(GetterInputOptChild);
    const GetterOutputOpt = @FieldType(rule.ValueOutput, "getters");
    const GetterOutput = zx.facade.DerefOne(@typeInfo(GetterOutputOpt).optional.child);

    pub fn write(builder: *Builder, source: ir.StoreTable, target: []u32) Builder.Error!void {
        std.debug.assert(source.count() == target.len);

        if (target.len == 0) return;

        var buffer: [1024]u8 = undefined;
        var first = std.heap.BufferFirstAllocator.init(&buffer, builder.allocator);
        var scratch = std.heap.ArenaAllocator.init(first.allocator());

        defer scratch.deinit();

        const slots = zx.columns.view(Slots, source);
        const source_val: Source = .{ .slots = rx.ptrOrVal(SlotsField, &slots), .getters = null };
        _ = try bind(builder, scratch.allocator(), &source_val, target, null);
    }

    fn bind(builder: *Builder, scratch: std.mem.Allocator, source: *const Source, target: ?[]u32, getters: ?*const GetterInput) Builder.Error!GetterOutputOpt {
        const storage = &builder.stores;
        const existing = storage.paths.items.len;
        const registered = zx.columns.view(Slots, storage.view());

        const input: Input = .{
            .registered = rx.ptrOrVal(RegisteredField, &registered),
            .source = rx.ptrOrVal(SourceField, source),
            .count = if (target) |slots| slots.len else source.getters.?.count,
            .getters = if (getters) |g| rx.ptrOrVal(GetterInputOptChild, g) else null,
        };

        const result = rule.executeCanonical(scratch, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return error.InvalidModule,
        };

        if (!result.compatible) return error.InvalidModule;

        const slots = result.slots;
        const total = slots.paths.len;

        if (total > std.math.maxInt(u32)) return error.OutOfMemory;
        try zx.columns.storage.reserve(storage, builder.allocator, total - existing);
        try Linker.writeText(builder.allocator, storage.paths.unusedCapacitySlice()[0 .. total - existing], .{ .borrowed = false, .values = slots.paths[existing..] });

        storage.paths.items.len = total;

        storage.types.appendSliceAssumeCapacity(slots.types[existing..]);
        storage.handles.appendNTimesAssumeCapacity("", total - existing);

        storage.readable.items.len = total;
        storage.writable.items.len = total;

        @memcpy(storage.readable.items, slots.readable);
        @memcpy(storage.writable.items, slots.writable);

        if (target) |destination| @memcpy(destination, result.mapping);

        return result.getters;
    }
    pub fn publishGetters(builder: *Builder, scratch: std.mem.Allocator, first_constant: u32, getters: []const Binding, span: zx.Span) Builder.Error!@FieldType(GetterOutput, "constants") {
        const count = getters.len;
        const expressions = &builder.expressions;
        const symbols = &builder.symbols;

        if (count > std.math.maxInt(u32) - symbols.count()) return error.OutOfMemory;
        try expressions.reserveHeaders(builder.allocator, count);
        try builder.bindings.ensureUnusedCapacity(builder.allocator, count);

        const SpanField = @FieldType(GetterInput, "span");
        const span_val: zx.facade.DerefOne(SpanField) = .{ .start = span.start, .end = span.end };

        const input: GetterInput = .{
            .span = rx.ptrOrVal(SpanField, &span_val),
            .first_symbol = @intCast(symbols.count()),
            .first_expression = @intCast(expressions.count()),
            .first_constant = first_constant,
            .copy_tag = @backingInt(ir.SymbolTable.Ownership.Copy),
        };

        const paths = zx.memory.borrowTextColumn("path", getters);
        const names = zx.memory.borrowTextColumn("name", getters);
        const types = zx.memory.borrowReadColumn(zx.ir.TypeId, "type_id", getters);

        const incoming: Getters = .{
            .paths = zx.columns.pointer(@FieldType(Getters, "paths"), &paths),
            .names = zx.columns.pointer(@FieldType(Getters, "names"), &names),
            .types = zx.columns.pointer(@FieldType(Getters, "types"), &types),
            .count = getters.len,
        };

        const empty = zx.columns.view(Slots, @as(ir.StoreTable, .{}));
        const source_val: Source = .{ .slots = rx.ptrOrVal(SlotsField, &empty), .getters = rx.ptrOrVal(GettersOptChild, &incoming) };
        const result = (try bind(builder, scratch, &source_val, null, &input)).?;

        try Linker.publishSymbols(builder, result.symbols);

        inline for (@typeInfo(zx.facade.DerefOne(@TypeOf(result.expressions))).@"struct".field_names) |name| {
            const column = &@field(expressions, name);

            column.appendSliceAssumeCapacity(zx.columns.slice([]const std.meta.Elem(@TypeOf(column.items)), @field(result.expressions, name)));
        }

        builder.bindings.appendSliceAssumeCapacity(@ptrCast(result.constants.constant_symbols));

        return result.constants;
    }
};

/// Borrowed symbol names and string literals must outlive the destination program.
pub const inlineValue = Linker.inlineValue;

const Linker = struct {
    const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxInlineExpression", "rx_inline_expression");
    const Request = entry.ValueInput;
    const PlanField = @FieldType(Request, "plan");
    const ControlField = @FieldType(Request, "control");
    const Control = zx.facade.DerefOne(ControlField);
    const ScopeField = @FieldType(Request, "scope");
    const SourceField = @FieldType(Request, "source");
    const SourcePayload = zx.facade.DerefOne(SourceField);
    const NamesField = @FieldType(SourcePayload, "names");
    const ExprsField = @FieldType(Request, "expressions");
    const Error = Builder.Error;

    fn run(builder: *Builder, program: *const ir.Program, borrow_text: bool, allocator: std.mem.Allocator) Error!ir.ExprId {
        const target = builder.symbols.view();
        const table = &program.expressions;
        const storage = &builder.expressions;
        const expressions = zx.columns.view(zx.facade.DerefOne(ExprsField), table.*);

        const plan_val: zx.facade.DerefOne(PlanField) = .{
            .base = storage.count(),
            .function_count = program.functions.count(),
            .store_count = program.stores.count(),
        };

        const control_val: Control = .{
            .root = if (program.body.root) |root| @backingInt(root) else null,
            .control = zx.columns.pointer(@FieldType(Control, "control"), program.body.control),
        };

        const scope_val: zx.facade.DerefOne(ScopeField) = .{ .active = @ptrCast(builder.bindings.items), .target_names = target.names, .target_types = target.types };
        const names_val: zx.facade.DerefOne(NamesField) = .{ .values = program.symbols.names, .borrowed = borrow_text };

        const source_val: SourcePayload = .{
            .names = rx.ptrOrVal(NamesField, &names_val),
            .types = program.symbols.types,
            .span_start = program.symbols.span_start,
            .span_end = program.symbols.span_end,
            .copy_tag = @backingInt(ir.SymbolTable.Ownership.Copy),
        };

        const input: Request = .{
            .plan = rx.ptrOrVal(PlanField, &plan_val),
            .control = rx.ptrOrVal(ControlField, &control_val),
            .scope = rx.ptrOrVal(ScopeField, &scope_val),
            .source = rx.ptrOrVal(SourceField, &source_val),
            .expressions = rx.ptrOrVal(ExprsField, &expressions),
            .base_extra = storage.extra.items.len,
            .base_strings = storage.strings.items.len,
        };

        const planned = entry.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => return error.InvalidModule,
            else => return executionError(err),
        };

        if (planned.rejected) |status| {
            return switch (status) {
                .Ready => unreachable,
                .InvalidModule => error.InvalidModule,
                .OutOfMemory => error.OutOfMemory,
            };
        }

        const initial = planned.initial orelse return error.InvalidModule;
        const linked = planned.linked orelse return error.InvalidModule;
        const extra = linked.extra;
        const strings = linked.strings;

        try storage.reserveHeaders(builder.allocator, @intCast(initial.count));
        try storage.reserveColumns(builder.allocator, &.{"extra"}, extra.len);
        try storage.reserveColumns(builder.allocator, &.{"strings"}, strings.len);

        const text = storage.strings.unusedCapacitySlice()[0..strings.len];

        try writeText(builder.allocator, text, .{ .borrowed = borrow_text, .values = strings });

        errdefer if (!borrow_text) {
            for (text) |value| builder.allocator.free(value);
        };

        if (planned.publication.?.symbols) |rows| try publishSymbols(builder, rows);

        storage.extra.appendSliceAssumeCapacity(extra);

        storage.strings.items.len += strings.len;

        storage.lhs.appendSliceAssumeCapacity(linked.lhs);
        storage.rhs.appendSliceAssumeCapacity(linked.rhs);

        for (initial.ranges) |range| {
            const start: usize = @intCast(range.start);
            const end: usize = @intCast(range.end);

            storage.kinds.appendSliceAssumeCapacity(table.kinds[start..end]);
            storage.types.appendSliceAssumeCapacity(table.types[start..end]);
            storage.spans.appendSliceAssumeCapacity(table.spans[start * 2 .. end * 2]);
        }

        return @fromBackingInt(initial.returned);
    }
    fn executionError(err: anyerror) Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            error.IndexOutOfBounds, error.InvalidModule => error.InvalidModule,
            else => unreachable,
        };
    }

    /// Borrowed symbol names and string literals must live as long as the destination program.
    fn inlineValue(builder: *Builder, program: ir.Program, borrow_text: bool) Builder.Error!ir.ExprId {
        var buffer: [std.heap.page_size_min / 4]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, builder.linking_scratch.allocator());
        defer _ = builder.linking_scratch.reset(.retain_capacity);

        return run(builder, &program, borrow_text, scratch.allocator());
    }
    fn writeText(allocator: std.mem.Allocator, target: [][]const u8, text: anytype) std.mem.Allocator.Error!void {
        if (text.borrowed) {
            @memcpy(target, text.values);

            return;
        }

        var initialized: usize = 0;

        errdefer for (target[0..initialized]) |value| allocator.free(value);

        for (target, text.values) |*slot, value| {
            slot.* = try allocator.dupe(u8, value);
            initialized += 1;
        }
    }

    fn publishSymbols(builder: *Builder, rows: anytype) std.mem.Allocator.Error!void {
        const source: ir.SymbolTable = .{
            .names = rows.names.values,
            .types = rows.types,
            .span_start = rows.span_start,
            .span_end = rows.span_end,
        };

        try builder.symbols.appendFresh(builder.allocator, source, 0, rows.names.borrowed);
    }
};
