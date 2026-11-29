const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const columns = zx.columns;

pub fn types(allocator: std.mem.Allocator, names: []const []const u8, ids: []const u32) std.mem.Allocator.Error![]const zx.ir.Export {
    const entry = @import("generated_analysis_publish_types");

    const request: std.meta.Child(entry.Input) = .{
        .names = names,
        .ids = ids,
    };

    const rows = entry.executeIn(allocator, &request) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return exportRows(allocator, rows);
}

pub fn exportRows(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const zx.ir.Export {
    if (rows.len == 0) return &.{};

    const result = try allocator.alloc(zx.ir.Export, rows.len);

    for (rows, result) |row, *slot| {
        slot.* = .{ .name = row.name, .type_id = @fromBackingInt(row.type_id) };
    }

    return result;
}

pub fn constants(allocator: std.mem.Allocator, scope: anytype, first: u64) std.mem.Allocator.Error![]const zx.ir.Constant {
    const entry = @import("generated_analysis_publish_constants");
    const Input = std.meta.Child(entry.Input);
    const Scope = @typeInfo(@FieldType(Input, "constant_scope")).optional.child;

    const request: Input = .{
        .constant_scope = if (scope) |scope_rows| zx.columns.pointer(Scope, scope_rows) else null,
        .constant_first = first,
    };

    const output = entry.executeIn(allocator, &request) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return constantRows(allocator, output);
}

pub fn constantRows(allocator: std.mem.Allocator, output: anytype) std.mem.Allocator.Error![]const zx.ir.Constant {
    if (!output.valid) unreachable;
    if (output.rows.len == 0) return &.{};

    const result = try allocator.alloc(zx.ir.Constant, output.rows.len);

    for (output.rows, result) |row, *slot| {
        slot.* = .{
            .name = row.name,
            .type_id = @fromBackingInt(row.type_id),
            .value = @import("../constants/input.zig").view(row),
        };
    }

    return result;
}

const Body = struct {
    symbols: ir.SymbolTable,
    expressions: ir.ExpressionTable,
    stores: ir.StoreTable,
    control: ir.ControlBody,
};

pub fn body(allocator: std.mem.Allocator, source: anytype) std.mem.Allocator.Error!Body {
    const entry = @import("generated_analysis_publish_body");
    const result = columns.invoke(entry.executeValue, allocator, source) catch |err| return failure(err);

    return bodyView(result);
}

pub fn bodyView(result: anytype) Body {
    return .{
        .symbols = columns.columns(ir.SymbolTable, result.symbols.*),
        .expressions = columns.columns(ir.ExpressionTable, result.expressions.*),
        .stores = columns.columns(ir.StoreTable, result.stores.*),
        .control = .{
            .control = columns.pointer(*const ir.ControlTable, result.control),
            .root = if (result.root) |id| @fromBackingInt(id) else null,
        },
    };
}

pub fn values(allocator: std.mem.Allocator, source: anytype) std.mem.Allocator.Error!struct {
    symbols: ir.SymbolTable,
    expressions: ir.ExpressionTable,
} {
    const entry = @import("generated_analysis_publish_values");
    const Input = std.meta.Child(entry.Input);

    const input: Input = .{
        .symbols = columns.pointer(@FieldType(Input, "symbols"), source.symbols),
        .expressions = columns.pointer(@FieldType(Input, "expressions"), source.expressions),
    };

    const result = columns.invoke(entry.executeValue, allocator, &input) catch |err| return failure(err);

    return .{
        .symbols = columns.columns(ir.SymbolTable, result.symbols.*),
        .expressions = columns.columns(ir.ExpressionTable, result.expressions.*),
    };
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };
}
