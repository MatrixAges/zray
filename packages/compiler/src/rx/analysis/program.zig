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
    const PlanInput = std.meta.Child(@typeInfo(@FieldType(Request, "plan")).optional.child);
    const PublicationSource = std.meta.Child(@typeInfo(@FieldType(Request, "source")).optional.child);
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
        const text: std.meta.Child(@FieldType(LiteralRows, "strings")) = .{ .values = table.strings, .borrowed = borrow_text };
        var literals: LiteralRows = undefined;

        inline for (literal_names) |name| {
            @field(literals, name) = if (comptime std.mem.eql(u8, name, "strings")) &text else @field(table, name);
        }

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
            .source = &.{
                .symbols = &.{
                    .names = &.{ .values = program.symbols.names, .borrowed = borrow_text },
                    .types = program.symbols.types,
                    .span_start = program.symbols.span_start,
                    .span_end = program.symbols.span_end,
                    .copy_tag = @backingInt(ir.SymbolTable.Ownership.Copy),
                },
                .literals = &literals,
            },
            .payload = null,
            .operands = null,
            .first = null,
        };

        const planned = try execute(allocator, &input);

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

        const publication = planned.publication.?;

        if (publication.symbols) |rows| try publishSymbols(builder, rows);

        const bases = try publishLiterals(builder, publication.literals);

        const payload: Payload = .{
            .kinds = zx.columns.slice(@FieldType(Payload, "kinds"), table.kinds),
            .payloads = table.payloads,
            .rows = initial.rows,
            .literals = &bases,
            .base = base,
            .count = count,
        };

        var operand_rows: operands.Frame = .{};

        operand_rows.initialize(storage, table);
        operand_rows.bind(initial.bindings, target.count(), program.symbols.count(), initial.rows);

        input.plan = null;
        input.source = null;
        input.payload = &payload;
        input.operands = &operand_rows.input;
        input.first = initial.first;

        if (initial.first != null) {
            const linked = (try execute(allocator, &input)).linked orelse return error.InvalidModule;

            try operands.publish(storage, builder.allocator, linked.columns);

            @memcpy(storage.payloads.unusedCapacitySlice()[0..count], linked.payloads);
        }

        commitHeaders(storage, table, initial.ranges, count);

        return @fromBackingInt(initial.returned);
    }
    fn execute(allocator: std.mem.Allocator, input: *const Request) Error!Output {
        return entry.executeIn(allocator, input) catch |err| switch (@as(anyerror, err)) {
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

    const LiteralRows = std.meta.Child(@FieldType(PublicationSource, "literals"));
    const LiteralBases = std.meta.Child(@FieldType(Payload, "literals"));
    const literal_names = @typeInfo(LiteralBases).@"struct".field_names;

    fn publishLiterals(builder: *Builder, rows: *const LiteralRows) Builder.Error!LiteralBases {
        const storage = &builder.expressions;
        var bases: LiteralBases = undefined;

        inline for (literal_names) |name| {
            const list = &@field(storage, name);
            const values = if (comptime std.mem.eql(u8, name, "strings")) rows.strings.values else @field(rows, name);

            @field(bases, name) = list.items.len;

            try storage.reserveColumns(builder.allocator, &.{name}, values.len);
        }

        const strings = rows.strings.values.len;

        try writeText(builder.allocator, storage.strings.unusedCapacitySlice()[0..strings], rows.strings);

        inline for (literal_names) |name| {
            if (comptime !std.mem.eql(u8, name, "strings")) @field(storage, name).appendSliceAssumeCapacity(@field(rows, name));
        }

        storage.strings.items.len += strings;

        return bases;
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
        const header_columns = columnIndices(false);
        const member_columns = columnIndices(true);

        fn columnIndices(comptime member: bool) [layouts.len][]const u64 {
            var result: [layouts.len][]const u64 = undefined;

            inline for (layouts, 0..) |layout, index| {
                const columns = if (member) layout.members[0..layout.members_len] else layout.header[0..layout.header_len];

                const indices = comptime blk: {
                    var values: [columns.len]u64 = undefined;

                    for (columns, &values) |column, *value| value.* = @backingInt(column);

                    break :blk values;
                };

                result[index] = &indices;
            }

            return result;
        }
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
                    .header_columns = &header_columns,
                    .member_columns = &member_columns,
                    .evaluation_column = evaluation_column,
                    .lengths = &self.lengths,
                    .length_slots = &length_slots,
                };
            }
            pub fn bind(self: *Frame, bindings: []const u32, locals_base: usize, symbol_count: usize, expressions: []const u32) void {
                self.symbols = .{ .bindings = bindings, .locals_base = locals_base, .count = symbol_count };
                self.input.mapping = expressions;
            }
        };
        fn publish(storage: *ir.ExpressionStorage, allocator: std.mem.Allocator, columns: anytype) std.mem.Allocator.Error!void {
            inline for (column_names, 0..) |name, index| {
                const target = &@field(storage, name);
                const Item = std.meta.Elem(@TypeOf(target.items));
                const values = columns[index];

                const items: []const Item = switch (Item) {
                    u32 => values.words orelse &.{},
                    ?u32 => values.symbols orelse &.{},
                    else => @ptrCast(values.bytes orelse &.{}),
                };

                if (items.len != 0) {
                    try storage.reserveColumns(allocator, &.{name}, items.len);

                    target.appendSliceAssumeCapacity(items);
                }
            }
        }
    };
};
