const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Builder = @import("../../program.zig").Builder;
const Writer = @import("../control/writer.zig");
const Layout = @import("../../flow_compile.zig").Captures.Layout;
const binding_rule = @import("generated_rx_capture_bind");
const argument_rule = @import("generated_rx_capture_argument");
const Error = std.mem.Allocator.Error;

fn bindGenerated(builder: *Builder, writer: *Writer, cursor: *Writer.Cursor, input_type: ir.TypeId, captures: Parameters, span: zx.Span) Error!void {
    std.debug.assert(builder.symbols.count() == 0 and builder.expressions.count() == 0 and builder.bindings.items.len == 0);

    const allocator = builder.allocator;
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var buffer: [4096]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    const Input = std.meta.Child(binding_rule.Input);

    const result = binding_rule.executeValue(scratch.allocator(), &Input{
        .prefix = &.{
            .types = zx.columns.storage.view([]const u32, captures.types),
            .span = &.{ .start = span.start, .end = span.end },
            .input_type = @backingInt(input_type),
            .constant = cursor.counts.constants,
        },
        .names = &.{ .source = captures.names, .positions = captures.positions },
    }) catch |err| return generationError(err);

    const symbols = &builder.symbols;
    const expressions = &builder.expressions;
    const count = captures.positions.len;

    errdefer {
        symbols.deinit(allocator);
        expressions.deinit(allocator);
        builder.bindings.deinit(allocator);
    }

    try zx.columns.storage.reserve(symbols, allocator, result.names.len);

    errdefer for (symbols.names.items) |name| allocator.free(name);
    for (result.names) |name| symbols.names.appendAssumeCapacity(try allocator.dupe(u8, name));
    try copyColumns(symbols, allocator, result.symbols);
    try copyColumns(expressions, allocator, result.expressions);
    try builder.bindings.appendSlice(allocator, @ptrCast(result.control.constant_symbols));

    const control = irColumns(ir.ControlTable, result.control);
    const columns = &writer.columns;

    inline for (.{ "statement_kinds", "statement_payloads" }) |field| {
        @memcpy(@field(columns, field).items[cursor.statement..][0..count], @field(control, field));
    }

    inline for (.{ "constant_symbols", "constant_values" }) |field| {
        @memcpy(@field(columns, field).items[cursor.counts.constants..][0..count], @field(control, field));
    }

    cursor.statement += @intCast(count);
    cursor.counts.constants += @intCast(count);
}

fn argumentGenerated(allocator: std.mem.Allocator, owner: []const u8, types: ir.TypeTable, environment_type: ir.TypeId, input_type: ir.TypeId, symbol_names: []const []const u8, layout: Layout, span: zx.Span) Error!ir.Program {
    const body = try allocator.create(ir.ControlTable);

    errdefer allocator.destroy(body);

    const Input = std.meta.Child(argument_rule.Input);

    const result = argument_rule.executeValue(allocator, &Input{
        .prefix = &.{
            .types = zx.columns.storage.view([]const u32, layout.source_types),
            .span = &.{ .start = span.start, .end = span.end },
            .input_type = @backingInt(environment_type),
            .constant = 0,
        },
        .parameter_types = zx.columns.storage.view([]const u32, layout.parameter_types),
        .result_type = @backingInt(input_type),
    }) catch |err| return generationError(err);

    body.* = irColumns(ir.ControlTable, result.control);

    var symbols = irColumns(ir.SymbolTable, result.symbols);

    symbols.names = symbol_names[0..symbols.types.len];

    return .{
        .file_name = owner,
        .types = types,
        .input_type = environment_type,
        .output_type = input_type,
        .symbols = symbols,
        .expressions = irColumns(ir.ExpressionTable, result.expressions),
        .body = .{ .control = body, .root = @fromBackingInt(0) },
    };
}

fn irColumns(comptime Table: type, source: anytype) Table {
    const Rows = @TypeOf(source);
    var table: Table = .{};

    inline for (@typeInfo(Rows).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "zx_origin")) continue;

        @field(table, name) = zx.columns.slice(@FieldType(Table, name), @field(source, name));
    }

    return table;
}

fn copyColumns(storage: anytype, allocator: std.mem.Allocator, source: anytype) Error!void {
    const Rows = @TypeOf(source);

    inline for (@typeInfo(Rows).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "zx_origin")) continue;

        const column = &@field(storage, name);

        try column.appendSlice(allocator, zx.columns.slice([]const std.meta.Elem(@TypeOf(column.items)), @field(source, name)));
    }
}

fn generationError(err: anyerror) Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };
}

const generated = @import("rx_options").generated_graph;

pub const Parameters = struct {
    names: []const []const u8,
    positions: []const u32,
    types: []const ir.TypeId,
};

pub fn bind(builder: *Builder, writer: *Writer, cursor: *Writer.Cursor, input_type: ir.TypeId, captures: Parameters, span: zx.Span) std.mem.Allocator.Error!void {
    if (comptime generated) return bindGenerated(builder, writer, cursor, input_type, captures, span);

    return @import("../control/seed.zig").bindCaptures(builder, writer, cursor, input_type, captures, span);
}

pub fn argument(allocator: std.mem.Allocator, owner: []const u8, types: ir.TypeTable, environment_type: ir.TypeId, input_type: ir.TypeId, symbol_names: []const []const u8, layout: Layout, span: zx.Span) std.mem.Allocator.Error!ir.Program {
    if (comptime generated) return argumentGenerated(allocator, owner, types, environment_type, input_type, symbol_names, layout, span);

    return @import("../control/seed.zig").captureArgument(allocator, owner, types, environment_type, input_type, symbol_names, layout, span);
}
