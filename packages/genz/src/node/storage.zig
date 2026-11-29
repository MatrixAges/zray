const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const Rows = @import("columns.zig").Rows;
const Columns = @import("columns.zig").Columns;
const payloads = @import("import_payloads.zig");
const Plain = payloads.Plain;
const Header = packed struct(u64) { offset: u32, tag: u32 };
const schema = @import("columns.zig").Schema;
const generated = @import("genz_options").generated_analysis;
pub const stored = @import("stored.zig");

const Self = @This();

allocator: std.mem.Allocator,
expressions: Rows(stored.Value(node.Expression), schema.Expressions) = .init(),
statements: Rows(stored.Value(node.Statement), schema.Statements) = .init(),
declaration_rows: Rows(stored.Value(node.Declaration), schema.Declarations) = .init(),
field_columns: Columns(node.Field, schema.Fields, "") = .init(),
arm_columns: Columns(node.SelectionArm, schema.Arms, "") = .init(),
pub fn init(allocator: std.mem.Allocator) Self {
    return .{ .allocator = allocator };
}

pub fn append(self: *Self, allocator: std.mem.Allocator, value: node.Expression) std.mem.Allocator.Error!node.ExpressionId {
    if (comptime generated) return @fromBackingInt(try self.appendDirect(allocator, "expressions", @as([]const node.Expression, &.{value})));

    return @fromBackingInt(try self.expressions.append(allocator, try stored.copy(self, allocator, value)));
}

pub fn get(self: *const Self, id: node.ExpressionId) stored.Value(node.Expression) {
    return self.expressions.get(@backingInt(id));
}

pub fn block(self: *Self, allocator: std.mem.Allocator, values: []const node.Statement) std.mem.Allocator.Error!node.Block {
    if (comptime generated) return .{
        .start = try self.appendDirect(allocator, "statements", values),
        .len = @intCast(values.len),
    };

    const start: u32 = @intCast(self.statements.tags.items.len);

    for (values) |value| _ = try self.statements.append(allocator, try stored.copy(self, allocator, value));

    return .{ .start = start, .len = @intCast(values.len) };
}

pub fn statement(self: *const Self, selected: node.Block, index: usize) stored.Value(node.Statement) {
    std.debug.assert(index < selected.len);

    return self.statements.get(selected.start + @as(u32, @intCast(index)));
}

pub fn fields(self: *Self, allocator: std.mem.Allocator, values: []const node.Field) std.mem.Allocator.Error!stored.Fields {
    const start: u32 = @intCast(self.field_columns.count());

    if (comptime generated) {
        try Plain.appendBorrowedRows(allocator, &self.field_columns, values);
    } else {
        try self.field_columns.reserve(allocator, values.len);
        for (values) |value| self.field_columns.append(value);
    }

    return .{ .start = start, .len = @intCast(values.len) };
}

pub fn arms(self: *Self, allocator: std.mem.Allocator, values: []const node.SelectionArm) std.mem.Allocator.Error!stored.Arms {
    const start: u32 = @intCast(self.arm_columns.count());

    if (comptime generated) {
        try Plain.appendBorrowedRows(allocator, &self.arm_columns, values);
    } else {
        try self.arm_columns.reserve(allocator, values.len);
        for (values) |value| self.arm_columns.append(value);
    }

    return .{ .start = start, .len = @intCast(values.len) };
}

pub fn declarations(self: *Self, allocator: std.mem.Allocator, values: []const node.Declaration) std.mem.Allocator.Error!stored.Declarations {
    if (comptime generated) return .{
        .start = try self.appendDirect(allocator, "declaration_rows", values),
        .len = @intCast(values.len),
    };

    const start: u32 = @intCast(self.declaration_rows.tags.items.len);

    for (values) |value| _ = try self.declaration_rows.append(allocator, try stored.copy(self, allocator, value));

    return .{ .start = start, .len = @intCast(values.len) };
}

pub fn selectDeclarations(self: *Self, allocator: std.mem.Allocator, indices: []const u32) (std.mem.Allocator.Error || error{InvalidAst})!stored.Declarations {
    const rows = &self.declaration_rows;
    const start = rows.tags.items.len;

    if (indices.len > std.math.maxInt(u32) - start) return error.OutOfMemory;
    for (indices) |index| if (index >= start) return error.InvalidAst;
    try rows.tags.ensureUnusedCapacity(allocator, indices.len);
    try rows.offsets.ensureUnusedCapacity(allocator, indices.len);

    for (indices) |index| {
        rows.tags.appendAssumeCapacity(rows.tags.items[index]);
        rows.offsets.appendAssumeCapacity(rows.offsets.items[index]);
    }

    return .{ .start = @intCast(start), .len = @intCast(indices.len) };
}

pub fn materializeDeclaration(self: *const Self, allocator: std.mem.Allocator, index: u32) std.mem.Allocator.Error!node.Declaration {
    return switch (self.declaration_rows.get(index)) {
        .function => .{ .function = try self.materializeFunction(allocator, index) },
        inline else => |payload, tag| @unionInit(node.Declaration, @tagName(tag), payload),
    };
}

pub fn materializeFunction(self: *const Self, allocator: std.mem.Allocator, index: u32) std.mem.Allocator.Error!node.Function {
    const value = self.declaration_rows.get(index).function;

    const parameters = if (comptime generated)
        try self.borrowedParameters(allocator, value.parameters)
    else
        try self.seedParameters(allocator, value.parameters);

    return .{
        .name = value.name,
        .parameters = parameters,
        .return_type = value.return_type,
        .body = value.body,
        .exported = value.exported,
        .abi_export = value.abi_export,
        .inlined = value.inlined,
        .calling_convention = value.calling_convention,
    };
}

fn borrowedParameters(self: *const Self, allocator: std.mem.Allocator, range: stored.Fields) std.mem.Allocator.Error![]const node.Field {
    const columns = &self.field_columns.fields;
    const start = range.start;
    const count = range.len;

    return materializeFields(allocator, &.{
        .name = columns.name.values.items[start..][0..count],
        .value = columns.value.values.items[start..][0..count],
        .default_value = columns.default_value.values.items[start..][0..count],
        .comptime_parameter = columns.comptime_parameter.values.items[start..][0..count],
    }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidAst => unreachable,
    };
}

/// Materializes standalone fields; borrowed text must outlive the returned descriptors.
pub fn materializeFields(allocator: std.mem.Allocator, source: anytype) payloads.Error![]const node.Field {
    if (generated) {
        const entry = @import("generated_node_materialize_fields");
        const Input = std.meta.Child(entry.Input);
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var scratch_buf: [1024]u8 = undefined;
        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());
        const input = zx.columns.view(Input, source);
        const result = zx.columns.invoke(entry.executeValue, fallback.allocator(), &input) catch |err| return payloads.failure(err);

        if (!result.valid) return error.InvalidAst;

        const materialized = try allocator.alloc(node.Field, result.fields.len);

        for (materialized, result.fields) |*item, field| item.* = .{
            .name = field.name,
            .value = @fromBackingInt(field.value),
            .default_value = if (field.default_value) |id| @fromBackingInt(id) else null,
            .comptime_parameter = field.comptime_parameter,
        };

        return materialized;
    }

    const count = source.name.len;

    inline for (@typeInfo(std.meta.Child(@TypeOf(source))).@"struct".field_names) |name| {
        if (@field(source, name).len != count) return error.InvalidAst;
    }

    const result = try allocator.alloc(node.Field, count);

    for (result, 0..) |*item, index| item.* = .{
        .name = source.name[index],
        .value = @fromBackingInt(source.value[index]),
        .default_value = if (source.default_value[index]) |id| @fromBackingInt(id) else null,
        .comptime_parameter = source.comptime_parameter[index],
    };

    return result;
}

fn seedParameters(self: *const Self, allocator: std.mem.Allocator, range: stored.Fields) std.mem.Allocator.Error![]const node.Field {
    const parameters = try allocator.alloc(node.Field, range.len);

    for (parameters, 0..) |*parameter, offset| parameter.* = self.field_columns.get(range.start + offset);

    return parameters;
}

fn appendDirect(self: *Self, allocator: std.mem.Allocator, comptime field: []const u8, values: anytype) std.mem.Allocator.Error!u32 {
    const entry = @import("generated_direct_ast_range");
    const table = &@field(self, field);
    const start = table.tags.items.len;

    if (values.len == 0) return @intCast(start);
    if (values.len > std.math.maxInt(u32) - start) return error.OutOfMemory;
    try table.tags.ensureUnusedCapacity(allocator, values.len);
    try table.offsets.ensureUnusedCapacity(allocator, values.len);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var local: [256]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&local, arena.allocator());
    const headers = try scratch.allocator().alloc(u64, values.len);
    var count: usize = 0;

    for (values, headers) |source, *packed_header| {
        const value = stored.copy(self, allocator, source) catch break;
        const header = table.prepare(allocator, value) catch break;
        packed_header.* = @bitCast(Header{ .offset = header.offset, .tag = @backingInt(header.tag) });
        count += 1;
    }

    const input: std.meta.Child(entry.Input) = .{ .headers = headers[0..count] };

    const result = @import("zx").columns.invoke(entry.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    const Tag = std.meta.Elem(@TypeOf(table.tags.items));

    for (result.tags) |tag| table.tags.appendAssumeCapacity(@as(Tag, @fromBackingInt(@intCast(tag))));

    table.offsets.appendSliceAssumeCapacity(result.offsets);

    if (count != values.len) return error.OutOfMemory;

    return @intCast(start);
}
