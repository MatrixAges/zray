const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Module = @import("module.zig");
const Plan = @import("program/control/writer.zig").Plan;
const Writer = @import("program/control/writer.zig");
const Statements = @import("program/statements.zig");
const Capture = @import("program/capture/source.zig");

pub const Options = struct {
    owner: []const u8,
    types: ir.TypeTable,
    input_type: ir.TypeId,
    output_type: ir.TypeId,
    captures: ?Capture.Parameters = null,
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
    var buffer: [std.heap.page_size_min / 8]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const temporary = scratch.allocator();
    var writer = try Writer.init(builder.allocator, contract.flow.block_count);

    errdefer writer.columns.deinit(builder.allocator);

    const capture_count = if (contract.captures) |captures| captures.types.len else 0;

    const blocks = Plan.Blocks{
        .firsts = writer.columns.block_first.items,
        .counts = writer.columns.block_count.items,
    };

    const plan = try Plan.make(temporary, contract.flow, blocks, capture_count, @backingInt(contract.output_type) == @backingInt(ir.Scalar.void));
    const unit = plan.root();
    const row = plan.rows[unit];
    var cursor = Writer.Cursor.init(row.first);

    try writer.reserve(builder.allocator, plan.size);

    const start = zx.Span{ .start = 0, .end = 0 };

    if (contract.captures) |captures| {
        try Capture.bind(builder, &writer, &cursor, contract.input_type, captures, start);
    } else {
        const input = try builder.symbol("$in", contract.input_type, start);

        if (@backingInt(contract.input_type) != @backingInt(ir.Scalar.void)) try builder.bindings.append(builder.allocator, input);
    }

    const statements = Statements{ .builder = builder, .flow = contract.flow, .plan = plan, .writer = &writer, .calls = contract.calls, .retain_metadata = contract.retain_metadata };
    const root = try statements.lower(temporary, &cursor);

    return writer.columns.finish(builder.allocator, root);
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
    linking_scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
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
        const index = @backingInt(id);

        return .{ .start = @intCast(self.expressions.span_start.items[index]), .end = @intCast(self.expressions.span_end.items[index]) };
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
    const rule = @import("generated_rx_program_store_bind");
    const Input = std.meta.Child(rule.Input);
    const Source = std.meta.Child(@FieldType(Input, "source"));
    const Slots = std.meta.Child(@FieldType(Source, "slots"));
    const Getters = std.meta.Child(@typeInfo(@FieldType(Source, "getters")).optional.child);

    pub fn write(builder: *Builder, source: ir.StoreTable, target: []u32) Builder.Error!void {
        std.debug.assert(source.count() == target.len);

        const slots = zx.columns.view(Slots, source);

        return bind(builder, &.{ .slots = &slots, .getters = null }, target);
    }

    pub fn reads(builder: *Builder, getters: []const Binding, target: []u32) Builder.Error!void {
        std.debug.assert(getters.len == target.len);

        const paths = zx.memory.borrowTextColumn("path", getters);
        const types = zx.memory.borrowReadColumn(ir.TypeId, "type_id", getters);
        const incoming: Getters = .{ .paths = @ptrCast(&paths), .types = @ptrCast(&types), .count = getters.len };
        const empty = zx.columns.view(Slots, @as(ir.StoreTable, .{}));

        return bind(builder, &.{ .slots = &empty, .getters = &incoming }, target);
    }
    fn bind(builder: *Builder, source: *const Source, target_arg: []u32) Builder.Error!void {
        if (target_arg.len == 0) return;

        var buffer: [1024]u8 = undefined;
        var first = std.heap.BufferFirstAllocator.init(&buffer, builder.allocator);
        var scratch = std.heap.ArenaAllocator.init(first.allocator());

        defer scratch.deinit();

        const storage = &builder.stores;
        const existing = storage.paths.items.len;
        const registered = zx.columns.view(Slots, storage.view());

        const input: Input = .{
            .registered = &registered,
            .source = source,
            .count = target_arg.len,
        };

        const result = rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return error.InvalidModule,
        };

        if (!result.compatible) return error.InvalidModule;
        if (existing + result.appended.len > std.math.maxInt(u32)) return error.OutOfMemory;

        @memcpy(storage.readable.items, result.readable[0..existing]);
        @memcpy(storage.writable.items, result.writable[0..existing]);

        if (result.appended.len != 0) {
            const total = existing + result.appended.len;

            inline for (@typeInfo(ir.StoreStorage).@"struct".field_names) |name| {
                try @field(storage, name).ensureTotalCapacity(builder.allocator, total);
            }

            errdefer {
                for (storage.paths.items[existing..]) |path| builder.allocator.free(path);

                inline for (@typeInfo(ir.StoreStorage).@"struct".field_names) |name| {
                    @field(storage, name).items.len = existing;
                }
            }

            for (result.appended) |item| {
                const path = if (item.path.len == 0) "" else try builder.allocator.dupe(u8, item.path);

                storage.paths.appendAssumeCapacity(path);
                storage.types.appendAssumeCapacity(item.type_id);
                storage.handles.appendAssumeCapacity("");
                storage.readable.appendAssumeCapacity(item.readable);
                storage.writable.appendAssumeCapacity(item.writable);
            }
        }

        @memcpy(target_arg, result.mapping);
    }

    const Columns = @import("store/references.zig").Bindings.Columns;
    const getter_rule = @import("generated_rx_link_store_get");
    const GetterInput = std.meta.Child(getter_rule.Input);

    pub fn publishGetters(builder: *Builder, writer: *Writer, cursor: *Writer.Cursor, getters: []const Binding, span: zx.Span) Builder.Error!void {
        const count = getters.len;
        const expressions = &builder.expressions;
        const symbols = &builder.symbols;
        const fields = @typeInfo(ir.SymbolStorage).@"struct".field_names;

        if (count > std.math.maxInt(u32) - symbols.count()) return error.OutOfMemory;
        try expressions.reserveColumns(builder.allocator, &.{"stores"}, count);

        const slots = expressions.stores.unusedCapacitySlice()[0..count];

        try reads(builder, getters, slots);
        try expressions.reserveHeaders(builder.allocator, count);

        inline for (fields) |name| try @field(symbols, name).ensureUnusedCapacity(builder.allocator, count);

        try builder.bindings.ensureUnusedCapacity(builder.allocator, count);

        const getters_view = Columns.init(getters);
        const Kind = std.meta.Elem(@FieldType(ir.ExpressionTable, "kinds"));
        var arena = std.heap.ArenaAllocator.init(builder.allocator);

        defer arena.deinit();

        var scratch_bytes: [4096]u8 = undefined;
        var fallback = std.heap.BufferFirstAllocator.init(&scratch_bytes, arena.allocator());

        const input: GetterInput = .{
            .getters = &getters_view.view(std.meta.Child(@FieldType(GetterInput, "getters"))),
            .span = &.{ .start = span.start, .end = span.end },
            .first_payload = @intCast(expressions.stores.items.len),
            .kind = @backingInt(Kind.StoreGet),
            .copy_tag = @backingInt(ir.SymbolTable.Ownership.Copy),
            .first_symbol = @intCast(symbols.count()),
            .first_expression = @intCast(expressions.count()),
        };

        const result = getter_rule.executeIn(fallback.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidModule,
        };

        for (result.symbols) |row| {
            const name = try builder.allocator.dupe(u8, row.name);

            symbols.names.appendAssumeCapacity(name);
            symbols.types.appendAssumeCapacity(row.type_id);
            symbols.span_start.appendAssumeCapacity(row.start);
            symbols.span_end.appendAssumeCapacity(row.end);
            symbols.ownership.appendAssumeCapacity(@fromBackingInt(@as(@typeInfo(ir.SymbolTable.Ownership).@"enum".tag_type, @intCast(row.ownership))));
        }

        for (result.expressions) |row| {
            _ = expressions.appendHeader(@fromBackingInt(@intCast(row.kind)), row.payload, @fromBackingInt(row.type_id), .{
                .start = @intCast(row.start),
                .end = @intCast(row.end),
            });
        }

        expressions.stores.items.len += count;

        for (result.constants) |row| {
            writer.constant(cursor, @fromBackingInt(row.symbol), @fromBackingInt(row.value));
        }

        for (result.bindings) |id| {
            builder.bindings.appendAssumeCapacity(@fromBackingInt(id));
        }
    }
};
