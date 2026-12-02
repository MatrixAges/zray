const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const functions = @import("../../function_body.zig");
const Publication = enum { Types, Dependency, Entry };

pub const Plan = struct {
    id: ?ir.FunctionId,
    append: bool,
    body: @FieldType(@import("../../module_record.zig"), "body"),
    own_function: ?ir.FunctionId,
    ownership_count: ?usize,
};

const Request = struct {
    entry: bool,
    declared: bool,
    linked: usize,
    check_ownership: bool,
};

pub fn module(program: *const ir.Program, request: Request) std.mem.Allocator.Error!Plan {
    const entry = request.entry;
    const declared = request.declared;
    const linked = request.linked;
    const check_ownership = request.check_ownership;
    const append = !program.type_only;
    const id = if (append) @as(ir.FunctionId, @fromBackingInt(@as(u32, @intCast(linked)))) else null;
    const recursive = !program.type_only and declared and functions.calls(program.expressions, id.?);
    const publication: Publication = if (program.type_only) .Types else if (entry) .Entry else .Dependency;

    return .{
        .id = id,
        .append = append,
        .body = body(publication, id),
        .own_function = if (recursive) id else null,
        .ownership_count = if (check_ownership) linked + @intFromBool(append) - @intFromBool(!program.type_only and !recursive) else null,
    };
}

fn body(publication: Publication, id: ?ir.FunctionId) @FieldType(@import("../../module_record.zig"), "body") {
    return switch (publication) {
        .Types => .types,
        .Entry => .entry,
        .Dependency => .{ .function = id.? },
    };
}

const Entry = struct {
    body: ?ir.FunctionId,
    forward: ?ir.FunctionId,
    native: bool,
    visible_count: usize,
};

fn installBody(program: *ir.Program, function: ir.Function) void {
    program.type_only = false;
    program.input_type = function.input_type;
    program.output_type = function.output_type;
    program.output_ownership = function.output_ownership;
    program.symbols = function.symbols;
    program.expressions = function.expressions;
    program.body = function.body;
    program.contracts = function.contracts;
    program.stores = function.stores;
    program.store_mode = function.store_mode;
}
