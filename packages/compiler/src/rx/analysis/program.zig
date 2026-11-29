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

/// Borrowed symbol names and string literals must outlive the destination program.
pub const inlineValue = Linker.inlineValue;

const Linker = struct {
    const entry = @import("generated_rx_inline_expression");
    const Request = std.meta.Child(entry.Input);
    const Payload = std.meta.Child(@typeInfo(@FieldType(Request, "payload")).optional.child);
    const Output = entry.Output;
    const PlanInput = std.meta.Child(std.meta.Child(@FieldType(Request, "plan")));
    const Error = Builder.Error;

    fn run(builder: *Builder, program: *const ir.Program, borrow_text: bool, allocator: std.mem.Allocator) Error!ir.ExprId {
        const target = builder.symbols.view();
        const table = &program.expressions;
        const storage = &builder.expressions;
        const base = storage.count();
        const block = program.body.block();
        const control = block.control;
        const symbol_end = @min(block.len, program.symbols.count());
        const symbol_start = @min(symbol_end, 1);
        const Body = std.meta.Child(@FieldType(PlanInput, "body"));
        const Expressions = std.meta.Child(@FieldType(PlanInput, "expressions"));

        var input: Request = .{
            .plan = &.{
                .body = &.{
                    .statement_kinds = zx.columns.slice(@FieldType(Body, "statement_kinds"), control.statement_kinds[block.first..][0..block.len]),
                    .statement_payloads = control.statement_payloads[block.first..][0..block.len],
                    .constant_symbols = control.constant_symbols,
                    .constant_values = control.constant_values,
                    .results = control.results,
                },
                .expressions = &.{
                    .kinds = zx.columns.slice(@FieldType(Expressions, "kinds"), table.kinds),
                    .payloads = table.payloads,
                    .references = table.references,
                    .projection_indices = table.projection_indices,
                    .projection_targets = table.projection_targets,
                },
                .scope = &.{
                    .names = program.symbols.names[symbol_start..symbol_end],
                    .types = program.symbols.types[symbol_start..symbol_end],
                    .active = @ptrCast(builder.bindings.items),
                    .target_names = target.names,
                    .target_types = target.types,
                },
                .base = base,
                .symbol_count = program.symbols.count(),
                .function_count = program.functions.count(),
                .store_count = program.stores.count(),
            },
            .symbols = null,
            .literals = null,
            .payload = null,
            .operands = null,
            .first = null,
        };

        const initial_effect: std.meta.Child(Store) = .{ .step = null };
        var store: Store = &initial_effect;
        var host: Publisher = .{ .builder = builder, .store_0 = &store };
        const planned = try execute(allocator, &input, &host);

        if (planned.rejected) |status| {
            return switch (status) {
                .Ready => unreachable,
                .InvalidModule => error.InvalidModule,
                .OutOfMemory => error.OutOfMemory,
            };
        }

        const initial = planned.initial orelse return error.InvalidModule;
        const count: usize = @intCast(initial.count);

        try storage.reserveHeaders(builder.allocator, count);

        input.plan = null;
        var symbols: SymbolColumns.Frame = .{};
        var literals: LiteralColumns.Frame = .{};

        if (try symbols.prepare(builder, &program.symbols, initial.bindings.len + 1, borrow_text)) input.symbols = &symbols.input;
        if (try literals.prepare(builder, table, borrow_text)) input.literals = &literals.input;

        if (input.symbols != null or input.literals != null) {
            const publication = (try execute(allocator, &input, &host)).publication.?;

            if (publication.symbols) |rows| try SymbolColumns.publish(builder, rows);
            if (publication.literals) |rows| try LiteralColumns.publish(builder, rows);
        }

        const target_payloads = storage.payloads.unusedCapacitySlice()[0..count];

        const payload: Payload = .{
            .kinds = zx.columns.slice(@FieldType(Payload, "kinds"), table.kinds),
            .payloads = table.payloads,
            .rows = initial.rows,
            .literals = &literals.bases,
            .base = base,
        };

        var operand_rows: operands.Frame = .{};

        operand_rows.initialize(storage, table);
        operand_rows.bind(initial.bindings, target.count(), program.symbols.count(), initial.rows);

        input.symbols = null;
        input.literals = null;
        input.payload = &payload;
        input.operands = &operand_rows.input;
        input.first = initial.first;
        host.payloads = target_payloads;
        host.rows = &operand_rows;
        _ = try execute(allocator, &input, &host);

        commitHeaders(storage, table, initial.ranges, count);

        return @fromBackingInt(initial.returned);
    }

    const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));

    const Publisher = struct {
        builder: *Builder,
        store_0: *Store,
        payloads: []u32 = undefined,
        rows: *operands.Frame = undefined,
        pub fn commit(self: *Publisher, pending: entry.zx_pending) Error!void {
            const effect = pending.store_0 orelse return;
            const step = effect.step orelse return error.InvalidModule;

            for (step.writes) |write| self.payloads[write.index] = write.value;
            if (step.patch) |patch| try self.rows.commit(self.builder, patch);
            if (step.operand) |operand| self.payloads[operand.index] = operand.value;
        }
    };

    fn execute(allocator: std.mem.Allocator, input: *const Request, host: *Publisher) Error!Output {
        return entry.executeIn(allocator, input, host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            error.Overflow, error.IntegerOverflow => if (input.plan != null) error.OutOfMemory else error.InvalidModule,
            error.IndexOutOfBounds, error.InvalidModule => error.InvalidModule,
            else => unreachable,
        };
    }
    fn commitHeaders(storage: *ir.ExpressionStorage, source: *const ir.ExpressionTable, ranges: anytype, count: usize) void {
        for (ranges) |range| {
            const start: usize = @intCast(range.start);
            const end: usize = @intCast(range.end);

            inline for (.{ "kinds", "types", "span_start", "span_end" }) |name| {
                @field(storage, name).appendSliceAssumeCapacity(@field(source, name)[start..end]);
            }
        }

        storage.payloads.items.len += count;
    }

    const generated = @import("rx_options").generated_graph;

    /// Borrowed symbol names and string literals must live as long as the destination program.
    fn inlineValue(builder: *Builder, program: ir.Program, borrow_text: bool) Builder.Error!ir.ExprId {
        var buffer: [std.heap.page_size_min / 4]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, builder.linking_scratch.allocator());
        defer _ = builder.linking_scratch.reset(.retain_capacity);

        if (comptime generated) {
            return run(builder, &program, borrow_text, scratch.allocator());
        }

        return @import("program/linking/seed.zig").inlineValue(builder, program, borrow_text, scratch.allocator());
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
    const LiteralColumns = struct {
        const Input = std.meta.Child(@typeInfo(@FieldType(Request, "literals")).optional.child);
        const Bases = std.meta.Child(@FieldType(Payload, "literals"));
        const names = @typeInfo(Bases).@"struct".field_names;

        pub const Frame = struct {
            input: Input = undefined,
            bases: Bases = undefined,
            strings: std.meta.Child(@FieldType(Input, "strings")) = undefined,
            pub fn prepare(self: *Frame, builder: *Builder, source: *const ir.ExpressionTable, borrow_text: bool) Builder.Error!bool {
                const storage = &builder.expressions;
                var populated = false;

                inline for (names) |name| {
                    const values = @field(source, name);
                    const target = &@field(storage, name);

                    @field(self.bases, name) = target.items.len;

                    if (values.len != 0) {
                        try storage.reserveColumns(builder.allocator, &.{name}, values.len);

                        populated = true;
                    }

                    if (comptime std.mem.eql(u8, name, "strings")) {
                        self.strings = .{ .values = values, .borrowed = borrow_text };
                        self.input.strings = &self.strings;
                    } else {
                        @field(self.input, name) = values;
                    }
                }

                return populated;
            }
        };
        pub fn publish(builder: *Builder, rows: *const Input) Builder.Error!void {
            const storage = &builder.expressions;
            const strings = rows.strings.values.len;

            try writeText(builder.allocator, storage.strings.unusedCapacitySlice()[0..strings], rows.strings);

            inline for (names) |name| {
                if (comptime !std.mem.eql(u8, name, "strings")) {
                    @field(storage, name).appendSliceAssumeCapacity(@field(rows, name));
                }
            }

            storage.strings.items.len += strings;
        }
    };
    const SymbolColumns = struct {
        const Input = std.meta.Child(@typeInfo(@FieldType(Request, "symbols")).optional.child);
        const fields = @typeInfo(ir.SymbolStorage).@"struct".field_names;
        const metadata = .{ "types", "span_start", "span_end" };
        pub const Frame = struct {
            input: Input = undefined,
            names: std.meta.Child(@FieldType(Input, "names")) = undefined,
            ownership: std.meta.Child(@FieldType(Input, "ownership")) = undefined,
            pub fn prepare(self: *Frame, builder: *Builder, source: *const ir.SymbolTable, first: usize, borrow_names: bool) Builder.Error!bool {
                const length = source.count() - first;
                const storage = &builder.symbols;

                if (length == 0) return false;
                if (length > std.math.maxInt(u32) - storage.count()) return error.OutOfMemory;

                inline for (fields) |name| {
                    try @field(storage, name).ensureUnusedCapacity(builder.allocator, length);
                }

                self.names = .{
                    .values = source.names[first..],
                    .borrowed = borrow_names,
                };

                self.ownership = .{
                    .count = length,
                    .copy_tag = @backingInt(ir.SymbolTable.Ownership.Copy),
                };

                self.input = .{
                    .names = &self.names,
                    .types = source.types[first..],
                    .span_start = source.span_start[first..],
                    .span_end = source.span_end[first..],
                    .ownership = &self.ownership,
                };

                return true;
            }
        };
        pub fn publish(builder: *Builder, rows: anytype) Builder.Error!void {
            const storage = &builder.symbols;
            const count = rows.names.values.len;

            try writeText(builder.allocator, storage.names.unusedCapacitySlice()[0..count], rows.names);

            inline for (metadata) |name| {
                @field(storage, name).appendSliceAssumeCapacity(@field(rows, name));
            }

            storage.ownership.appendSliceAssumeCapacity(@ptrCast(rows.ownership));

            storage.names.items.len += count;
        }
    };
    const operands = struct {
        const Source = std.meta.Child(@typeInfo(@FieldType(Request, "operands")).optional.child);
        const Symbols = std.meta.Child(@FieldType(Source, "symbols"));
        const Metadata = std.meta.Child(@FieldType(Source, "metadata"));
        const rules = @import("generated_rx_operand_layout");
        const Kind = rules.Input;
        const Column = std.meta.Elem(std.meta.Elem(@FieldType(Source, "headers")));

        const Layout = struct {
            header: [7]Column = undefined,
            members: [3]Column = undefined,
            header_len: usize,
            members_len: usize,
        };
        const layouts = blk: {
            @setEvalBranchQuota(100_000);

            var result: [@typeInfo(Kind).@"enum".field_names.len]Layout = undefined;

            for (&result, 0..) |*target, index| {
                var buffer: [2048]u8 = undefined;
                var scratch = std.heap.FixedBufferAllocator.init(&buffer);
                const layout = rules.executeValue(scratch.allocator(), @fromBackingInt(index)) catch unreachable;

                target.* = .{ .header_len = layout.header.len, .members_len = layout.members.len };

                @memcpy(target.header[0..target.header_len], layout.header);
                @memcpy(target.members[0..target.members_len], layout.members);
            }

            break :blk result;
        };

        const headers = blk: {
            var rows: [layouts.len][]const Column = undefined;

            for (&layouts, &rows) |*layout, *row| row.* = layout.header[0..layout.header_len];

            break :blk rows;
        };

        const column_names = @typeInfo(Column).@"enum".field_names;
        const empty_length = column_names.len;
        const evaluation_column = @backingInt(Column.object_evaluation_values);

        const length_slots = blk: {
            var slots: [1 + 2 * layouts.len]u64 = undefined;
            slots[0] = evaluation_column;

            for (layouts, 0..) |layout, index| {
                const first = 1 + index * 2;
                slots[first] = if (layout.header_len == 0) empty_length else @backingInt(layout.header[0]);
                slots[first + 1] = if (layout.members_len == 0) empty_length else @backingInt(layout.members[0]);
            }

            break :blk slots;
        };
        pub const Frame = struct {
            input: Source = undefined,
            symbols: Symbols = undefined,
            metadata: Metadata = undefined,
            lengths: [column_names.len + 1]u64 = undefined,
            pub fn initialize(self: *Frame, storage: *zx.ir.ExpressionStorage, source: *const zx.ir.ExpressionTable) void {
                comptime std.debug.assert(@sizeOf(std.meta.Elem(@TypeOf(source.kinds))) == @sizeOf(u8));

                inline for (column_names) |name| {
                    const column = @field(Column, name);

                    self.lengths[@backingInt(column)] = @field(storage, name).items.len;
                }

                self.lengths[empty_length] = 0;

                self.metadata = .{
                    .kinds = std.mem.sliceAsBytes(source.kinds),
                    .unary = std.mem.sliceAsBytes(source.unary_operators),
                    .binary = std.mem.sliceAsBytes(source.binary_operators),
                    .iteration = std.mem.sliceAsBytes(source.iteration_postconditions),
                    .collection = std.mem.sliceAsBytes(source.collection_kinds),
                    .transform = std.mem.sliceAsBytes(source.transform_kinds),
                    .scope = std.mem.sliceAsBytes(source.scope_borrows),
                };

                self.input = .{
                    .data = zx.columns.pointer(@FieldType(Source, "data"), source),
                    .metadata = &self.metadata,
                    .symbols = &self.symbols,
                    .mapping = &.{},
                    .headers = &headers,
                    .lengths = &self.lengths,
                    .length_slots = &length_slots,
                };
            }
            pub fn bind(self: *Frame, bindings: []const u32, locals_base: usize, symbol_count: usize, expressions: []const u32) void {
                self.symbols = .{ .bindings = bindings, .locals_base = locals_base, .count = symbol_count };
                self.input.mapping = expressions;
            }
            pub fn commit(self: *Frame, builder: *Builder, publication: anytype) Builder.Error!void {
                const storage = &builder.expressions;
                const layout = &layouts[publication.kind];
                const patch = publication.patch;
                const header = layout.header[0..layout.header_len];
                const members = layout.members[0..layout.members_len];

                for (header) |key| try reserveColumn(storage, builder.allocator, key, 1);
                for (members) |key| try reserveColumn(storage, builder.allocator, key, publication.count);

                if (patch.evaluation) |values| {
                    try reserveColumn(storage, builder.allocator, .object_evaluation_values, values.len);
                }

                for (header, patch.header) |key, cell| {
                    switch (key) {
                        inline else => |column| {
                            const target = &@field(storage, @tagName(column));
                            const Item = std.meta.Elem(@TypeOf(target.items));

                            const value: Item = switch (Item) {
                                u32 => cell.word.?,
                                ?u32 => cell.symbol,
                                bool => cell.byte.? != 0,
                                else => @fromBackingInt(@as(@typeInfo(Item).@"enum".tag_type, @intCast(cell.byte.?))),
                            };

                            target.appendAssumeCapacity(value);
                            self.lengths[@backingInt(column)] = target.items.len;
                        },
                    }
                }

                for (members, patch.members) |key, values| {
                    switch (key) {
                        inline else => |column| {
                            const target = &@field(storage, @tagName(column));
                            const Item = std.meta.Elem(@TypeOf(target.items));

                            switch (Item) {
                                u32 => target.appendSliceAssumeCapacity(values.words.?),
                                ?u32 => target.appendSliceAssumeCapacity(values.symbols.?),
                                bool => {
                                    const bytes = values.bytes.?;

                                    @memcpy(std.mem.sliceAsBytes(target.unusedCapacitySlice()[0..bytes.len]), bytes);

                                    target.items.len += bytes.len;
                                },
                                else => unreachable,
                            }

                            self.lengths[@backingInt(column)] = target.items.len;
                        },
                    }
                }

                if (patch.evaluation) |values| {
                    const target = &storage.object_evaluation_values;

                    target.appendSliceAssumeCapacity(values);

                    self.lengths[evaluation_column] = target.items.len;
                }
            }
        };
        fn reserveColumn(storage: *zx.ir.ExpressionStorage, allocator: std.mem.Allocator, key: Column, count: usize) std.mem.Allocator.Error!void {
            return switch (key) {
                inline else => |column| storage.reserveColumns(allocator, &.{@tagName(column)}, count),
            };
        }
    };
};
