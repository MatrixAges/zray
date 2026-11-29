const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Builder = @import("../../program.zig").Builder;
const entry = @import("generated_rx_inline_expression");
pub const Request = std.meta.Child(entry.Input);
pub const Payload = std.meta.Child(@typeInfo(@FieldType(Request, "payload")).optional.child);
const Output = @typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload;
const Plan = std.meta.Child(std.meta.Child(@FieldType(Request, "plan")));
const Error = Builder.Error;

pub fn run(builder: *Builder, program: *const ir.Program, borrow_text: bool, allocator: std.mem.Allocator) Error!ir.ExprId {
    const target = builder.symbols.view();
    const table = &program.expressions;
    const storage = &builder.expressions;
    const base = storage.count();
    const block = program.body.block();
    const control = block.control;
    const symbol_end = @min(block.len, program.symbols.count());
    const symbol_start = @min(symbol_end, 1);
    const Body = std.meta.Child(@FieldType(Plan, "body"));
    const Expressions = std.meta.Child(@FieldType(Plan, "expressions"));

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

    input.plan = null;
    var symbols: SymbolColumns.Frame = .{};
    var literals: LiteralColumns.Frame = .{};

    if (try symbols.prepare(builder, &program.symbols, initial.bindings.len + 1, borrow_text)) input.symbols = &symbols.input;
    if (try literals.prepare(builder, table, borrow_text)) input.literals = &literals.input;

    if (input.symbols != null or input.literals != null) {
        const publication = (try execute(allocator, &input)).publication.?;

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

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer arena.deinit();

    var bytes: [4096]u8 = undefined;
    var operand_rows: operands.Frame = .{};

    operand_rows.initialize(storage, table);
    operand_rows.bind(initial.bindings, target.count(), program.symbols.count(), initial.rows);

    input.symbols = null;
    input.literals = null;
    input.payload = &payload;
    input.operands = &operand_rows.input;
    input.first = initial.first;

    while (input.first != null) {
        var scratch = std.heap.BufferFirstAllocator.init(&bytes, arena.allocator());
        const step = (try execute(scratch.allocator(), &input)).step orelse return error.InvalidModule;

        for (step.writes) |write| target_payloads[write.index] = write.value;
        if (step.patch) |patch| try operand_rows.commit(builder, patch);
        if (step.operand) |operand| target_payloads[operand.index] = operand.value;

        input.first = step.next;
        _ = arena.reset(.retain_capacity);
    }

    commitHeaders(storage, table, initial.ranges, count);

    return @fromBackingInt(initial.returned);
}

fn execute(allocator: std.mem.Allocator, input: *const Request) Error!Output {
    return zx.columns.invoke(entry.executeValue, allocator, input) catch |err| switch (@as(anyerror, err)) {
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
pub fn inlineValue(builder: *Builder, program: ir.Program, borrow_text: bool) Builder.Error!ir.ExprId {
    var buffer: [std.heap.page_size_min / 4]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, builder.linking_scratch.allocator());
    defer _ = builder.linking_scratch.reset(.retain_capacity);

    if (comptime generated) {
        return run(builder, &program, borrow_text, scratch.allocator());
    }

    return @import("seed.zig").inlineValue(builder, program, borrow_text, scratch.allocator());
}

pub fn writeText(allocator: std.mem.Allocator, target: [][]const u8, text: anytype) std.mem.Allocator.Error!void {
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
