const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Module = @import("module.zig");
const Plan = @import("program/control/writer.zig").Plan;
const Writer = @import("program/control/writer.zig");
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
    var writer = try Writer.init(builder.allocator, contract.flow.block_count);

    errdefer writer.columns.deinit(builder.allocator);

    const blocks = Plan.Blocks{
        .firsts = writer.columns.block_first.items,
        .counts = writer.columns.block_count.items,
    };

    const plan = try Plan.make(temporary, contract, blocks);
    const unit = plan.root();
    const row = plan.rows[unit];
    var cursor = Writer.Cursor.init(row.first);

    try writer.reserve(builder.allocator, plan.size);

    const start = zx.Span{ .start = 0, .end = 0 };

    if (plan.capture != null) {
        try publishCapture(builder, &writer, &cursor, plan.capture.?);
    } else {
        const input = try builder.symbol("$in", contract.input_type, start);

        if (@backingInt(contract.input_type) != @backingInt(ir.Scalar.void)) try builder.bindings.append(builder.allocator, input);
    }

    const statements = Statements{ .builder = builder, .flow = contract.flow, .plan = plan, .writer = &writer, .calls = contract.calls, .retain_metadata = contract.retain_metadata };
    const root = try statements.lower(temporary, &cursor);

    return writer.columns.finish(builder.allocator, root);
}

fn publishCapture(builder: *Builder, writer: *Writer, cursor: *Writer.Cursor, plan: anytype) Builder.Error!void {
    const allocator = builder.allocator;

    errdefer {
        for (builder.symbols.names.items) |name| allocator.free(name);

        builder.symbols.deinit(allocator);
        builder.expressions.deinit(allocator);
        builder.bindings.deinit(allocator);
    }

    try builder.symbols.appendFresh(allocator, zx.columns.view(ir.SymbolTable, plan.symbols), 0, false);

    inline for (@typeInfo(ir.ExpressionStorage).@"struct".field_names) |name| {
        if (comptime @hasField(@TypeOf(plan.expressions.*), name)) {
            const column = &@field(builder.expressions, name);

            try column.appendSlice(allocator, zx.columns.slice([]const std.meta.Elem(@TypeOf(column.items)), @field(plan.expressions.*, name)));
        }
    }

    try builder.bindings.ensureUnusedCapacity(allocator, plan.control.constant_symbols.len);

    writer.publishConstants(cursor, plan.control, plan.statement, plan.constant, &builder.bindings);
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
    block_count: u32 = 0,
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

        self.block_count += @intFromBool(block);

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

    pub fn seedStore(self: *Self, value: ir.StoreSlot) Error!u32 {
        for (0..self.stores.count()) |index| {
            const slot = self.stores.at(index);

            if (!std.mem.eql(u8, slot.path, value.path)) continue;
            if (slot.type_id != value.type_id) return error.InvalidModule;

            self.stores.readable.items[index] = slot.readable or value.readable;
            self.stores.writable.items[index] = slot.writable or value.writable;

            return @intCast(index);
        }

        const id: u32 = @intCast(self.stores.count());

        try self.stores.append(self.allocator, .{ .path = try self.allocator.dupe(u8, value.path), .type_id = value.type_id, .readable = value.readable, .writable = value.writable });

        return id;
    }
    pub fn mergeInitializers(self: *Self, values: []const StoreInitializer, range: Registry.Range) Error!void {
        self.store_initializers.merge(self.allocator, values, range, &.{ .prefix = &self.base_functions, .local = &self.functions }, false) catch |err| return linkFailure(err);
    }
};

pub const StoreBindings = struct {
    const Binding = @import("store.zig").Binding;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxProgramStoreBind", "rx_program_store_bind");
    const Input = std.meta.Child(rule.Input);
    const Source = std.meta.Child(@FieldType(Input, "source"));
    const Slots = std.meta.Child(@FieldType(Source, "slots"));
    const Getters = std.meta.Child(@typeInfo(@FieldType(Source, "getters")).optional.child);
    const GetterInput = std.meta.Child(@typeInfo(@FieldType(Input, "getters")).optional.child);
    const GetterOutput = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(rule.Output), "getters")).optional.child);

    pub fn write(builder: *Builder, source: ir.StoreTable, target: []u32) Builder.Error!void {
        std.debug.assert(source.count() == target.len);

        if (target.len == 0) return;

        var buffer: [1024]u8 = undefined;
        var first = std.heap.BufferFirstAllocator.init(&buffer, builder.allocator);
        var scratch = std.heap.ArenaAllocator.init(first.allocator());

        defer scratch.deinit();

        const slots = zx.columns.view(Slots, source);

        _ = try bind(builder, scratch.allocator(), &.{ .slots = &slots, .getters = null }, target, null);
    }

    fn bind(builder: *Builder, scratch: std.mem.Allocator, source: *const Source, target: ?[]u32, getters: ?*const GetterInput) Builder.Error!?*const GetterOutput {
        const storage = &builder.stores;
        const existing = storage.paths.items.len;
        const registered = zx.columns.view(Slots, storage.view());

        const input: Input = .{
            .registered = &registered,
            .source = source,
            .count = if (target) |slots| slots.len else source.getters.?.count,
            .getters = getters,
        };

        const result = rule.executeIn(scratch, &input) catch |err| switch (@as(anyerror, err)) {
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

    const Columns = @import("store/references.zig").Bindings.Columns;

    pub fn publishGetters(builder: *Builder, writer: *Writer, cursor: *Writer.Cursor, getters: []const Binding, span: zx.Span) Builder.Error!void {
        const count = getters.len;
        const expressions = &builder.expressions;
        const symbols = &builder.symbols;

        if (count > std.math.maxInt(u32) - symbols.count()) return error.OutOfMemory;
        try expressions.reserveHeaders(builder.allocator, count);
        try builder.bindings.ensureUnusedCapacity(builder.allocator, count);

        var arena = std.heap.ArenaAllocator.init(builder.allocator);

        defer arena.deinit();

        var scratch_bytes: [4096]u8 = undefined;
        var fallback = std.heap.BufferFirstAllocator.init(&scratch_bytes, arena.allocator());

        const input: GetterInput = .{
            .span = &.{ .start = span.start, .end = span.end },
            .first_symbol = @intCast(symbols.count()),
            .first_expression = @intCast(expressions.count()),
            .first_constant = cursor.counts.constants,
            .copy_tag = @backingInt(ir.SymbolTable.Ownership.Copy),
        };

        const paths = zx.memory.borrowTextColumn("path", getters);
        const columns = Columns.init(getters);
        const incoming: Getters = .{ .paths = @ptrCast(&paths), .names = @ptrCast(&columns.names), .types = @ptrCast(&columns.types), .count = columns.count };
        const empty = zx.columns.view(Slots, @as(ir.StoreTable, .{}));
        const result = (try bind(builder, fallback.allocator(), &.{ .slots = &empty, .getters = &incoming }, null, &input)).?;

        try Linker.publishSymbols(builder, result.symbols);

        inline for (@typeInfo(std.meta.Child(@TypeOf(result.expressions))).@"struct".field_names) |name| {
            const column = &@field(expressions, name);

            column.appendSliceAssumeCapacity(zx.columns.slice([]const std.meta.Elem(@TypeOf(column.items)), @field(result.expressions, name)));
        }

        const size: u32 = @intCast(count);

        writer.publishConstants(cursor, result.constants, cursor.statement + size, cursor.counts.constants + size, &builder.bindings);
    }
};

/// Borrowed symbol names and string literals must outlive the destination program.
pub const inlineValue = Linker.inlineValue;

const Linker = struct {
    const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxInlineExpression", "rx_inline_expression");
    const Request = std.meta.Child(entry.Input);
    const Control = std.meta.Child(@FieldType(Request, "control"));
    const Publication = std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(entry.Output), "publication")));
    const Error = Builder.Error;

    fn run(builder: *Builder, program: *const ir.Program, borrow_text: bool, allocator: std.mem.Allocator) Error!ir.ExprId {
        const target = builder.symbols.view();
        const table = &program.expressions;
        const storage = &builder.expressions;
        const expressions = zx.columns.view(std.meta.Child(@FieldType(Request, "expressions")), table.*);

        const input: Request = .{
            .plan = &.{
                .base = storage.count(),
                .function_count = program.functions.count(),
                .store_count = program.stores.count(),
            },
            .control = &.{
                .root = if (program.body.root) |root| @backingInt(root) else null,
                .control = zx.columns.pointer(@FieldType(Control, "control"), program.body.control),
            },
            .scope = &.{ .active = @ptrCast(builder.bindings.items), .target_names = target.names, .target_types = target.types },
            .source = &.{
                .names = &.{ .values = program.symbols.names, .borrowed = borrow_text },
                .types = program.symbols.types,
                .span_start = program.symbols.span_start,
                .span_end = program.symbols.span_end,
                .copy_tag = @backingInt(ir.SymbolTable.Ownership.Copy),
            },
            .expressions = &expressions,
            .base_extra = storage.extra.items.len,
            .base_strings = storage.strings.items.len,
        };

        const planned = entry.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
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

    fn publishSymbols(builder: *Builder, rows: anytype) Builder.Error!void {
        const storage = &builder.symbols;
        const count = rows.names.values.len;

        if (count > std.math.maxInt(u32) - storage.count()) return error.OutOfMemory;

        inline for (@typeInfo(ir.SymbolStorage).@"struct".field_names) |name| {
            try @field(storage, name).ensureUnusedCapacity(builder.allocator, count);
        }

        try writeText(builder.allocator, storage.names.unusedCapacitySlice()[0..count], rows.names);

        inline for (.{ "types", "span_start", "span_end" }) |name| {
            @field(storage, name).appendSliceAssumeCapacity(@field(rows, name));
        }

        storage.ownership.appendSliceAssumeCapacity(@ptrCast(rows.ownership));

        storage.names.items.len += count;
    }
};
