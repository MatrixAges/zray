const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const coverage = @import("../../ir/verified_prefix.zig");

pub fn join(allocator: std.mem.Allocator, base: ir.FunctionTable, delta: ir.FunctionTable) std.mem.Allocator.Error!ir.FunctionTable {
    if (delta.count() == 0) return base;
    if (base.count() == 0) return delta;

    var result: ir.FunctionTable = .{};

    inline for (@typeInfo(ir.FunctionTable).@"struct".field_names) |name| {
        const first = @field(base, name);
        const second = @field(delta, name);
        const values = try allocator.alloc(std.meta.Elem(@TypeOf(first)), first.len + second.len);

        @memcpy(values[0..first.len], first);
        @memcpy(values[first.len..], second);
        @field(result, name) = values;
    }

    return result;
}

pub const Shared = struct {
    functions: *const ir.FunctionStorage,
    natives: *const ir.NativeModuleStorage,
    source_natives: ir.NativeModuleTable,
    type_count: usize,
    base_types: ?usize,
};

pub const Extension = struct { tail: ir.FunctionTable, total: u64, types: usize };

pub fn extend(backing: std.mem.Allocator, table: ir.FunctionTable, prefix: ir.FunctionTable, separate: ?*const ir.FunctionTable, shared: ?Shared) error{ InvalidModule, OutOfMemory }!Extension {
    const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "SourceLinkTail", "source_link_tail", .{ .wrap_out = true });
    const Input = std.meta.Child(rule.Input);
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const view = @import("zx").columns.view;
    const functions = view(Functions, table);
    const base = view(Functions, prefix);
    const suffix = if (separate) |part| view(Functions, part.*) else undefined;
    var prefix_storage: @import("../../ir/validate.zig").Coverage = .{};
    const borrowed = if (prefix.count() != 0) prefix_storage.bind(&table, &prefix, prefix.count(), true) else null;

    const input: Input = .{
        .functions = &functions,
        .base = &base,
        .suffix = if (separate != null) &suffix else null,
        .maximum_count = std.math.maxInt(u32),
        .coverage = if (borrowed) |*comparison| zx.columns.pointer(std.meta.Child(@FieldType(Input, "coverage")), comparison) else null,
        .shared = if (shared) |storage| &.{
            .same_functions = storage.base_types != null or sameView(prefix, storage.functions.view()),
            .same_natives = sameView(storage.source_natives, storage.natives.view()),
            .functions = storage.functions.count(),
            .types = storage.type_count,
            .base_types = storage.base_types,
            .size_limit = std.math.maxInt(usize),
        } else null,
    };

    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    var buffer: [4096]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const selected = rule.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    const result = selected orelse return error.InvalidModule;

    return .{
        .tail = switch (result.tail) {
            .Separate => separate.?.*,
            .Embedded => table.suffix(prefix.count()),
            .Exhausted => return error.OutOfMemory,
        },
        .total = result.total,
        .types = @intCast(result.types),
    };
}

fn sameView(left: anytype, right: @TypeOf(left)) bool {
    inline for (@typeInfo(@TypeOf(left)).@"struct".field_names) |name| {
        const a = @field(left, name);
        const b = @field(right, name);

        if (a.len != b.len or (a.len != 0 and a.ptr != b.ptr)) return false;
    }

    return true;
}

pub const Range = struct {
    first: u32,
    count: u32,
    prefix: u32,
    root: u32,
    types: u32,
    native_modules: u32,
};

pub fn range(first: usize, count: usize, prefix: usize, types: usize, native_modules: usize) std.mem.Allocator.Error!Range {
    const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "FunctionLinkRange", "function_link_range", .{ .wrap_out = true });

    const input: std.meta.Child(rule.Input) = .{
        .first = first,
        .count = count,
        .prefix = prefix,
        .types = types,
        .native_modules = native_modules,
    };

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const result = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return zx.columns.view(Range, result orelse return error.OutOfMemory);
}
