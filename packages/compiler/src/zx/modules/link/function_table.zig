const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn join(allocator: std.mem.Allocator, base: ir.FunctionTable, delta: ir.FunctionTable) std.mem.Allocator.Error!ir.FunctionTable {
    if (delta.count() == 0) return base;
    if (base.count() == 0) return delta;
    if (base.external.count() > std.math.maxInt(u32) - delta.external.count()) return error.OutOfMemory;

    var result: ir.FunctionTable = .{};
    const ext_offset: u32 = @intCast(base.external.count());

    inline for (ir.FunctionTable.hot_fields) |name| {
        const first = @field(base, name);
        const second = @field(delta, name);
        const values = try allocator.alloc(std.meta.Elem(@TypeOf(first)), first.len + second.len);

        @memcpy(values[0..first.len], first);

        if (comptime std.mem.eql(u8, name, "externals")) {
            for (second, values[first.len..]) |slot, *out| {
                out.* = if (slot) |idx| idx + ext_offset else null;
            }
        } else {
            @memcpy(values[first.len..], second);
        }

        @field(result, name) = values;
    }

    inline for (@typeInfo(ir.ExternalTable).@"struct".field_names) |name| {
        const first = @field(base.external, name);
        const second = @field(delta.external, name);
        const values = try allocator.alloc(std.meta.Elem(@TypeOf(first)), first.len + second.len);

        @memcpy(values[0..first.len], first);
        @memcpy(values[first.len..], second);
        @field(result.external, name) = values;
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

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn extend(backing: std.mem.Allocator, table: ir.FunctionTable, prefix: ir.FunctionTable, separate: ?*const ir.FunctionTable, shared: ?Shared) error{ InvalidModule, OutOfMemory }!Extension {
    const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "SourceLinkTail", "source_link_tail", .{ .wrap_out = true });
    const Input = rule.ValueInput;
    const Functions = zx.facade.DerefOne(@FieldType(Input, "functions"));
    const FunctionsExternal = zx.facade.DerefOne(@FieldType(Functions, "external"));
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    var buffer: [4096]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
    var functions: Functions = undefined;
    var functions_ext: FunctionsExternal = undefined;

    try ir.FunctionTable.bindAlloc(Functions, scratch.allocator(), &functions, &functions_ext, &table);

    var base: Functions = undefined;
    var base_ext: FunctionsExternal = undefined;

    try ir.FunctionTable.bindAlloc(Functions, scratch.allocator(), &base, &base_ext, &prefix);

    var suffix: Functions = undefined;
    var suffix_ext: FunctionsExternal = undefined;

    if (separate) |part| try ir.FunctionTable.bindAlloc(Functions, scratch.allocator(), &suffix, &suffix_ext, part);

    var prefix_storage: @import("../../ir/validate.zig").Coverage = .{};
    const borrowed = if (prefix.count() != 0) prefix_storage.bind(&table, &prefix, prefix.count(), true) else null;
    const SharedView = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "shared")).optional.child);

    const shared_view: ?SharedView = if (shared) |storage| .{
        .same_functions = storage.base_types != null or sameView(prefix, storage.functions.view()),
        .same_natives = sameView(storage.source_natives, storage.natives.view()),
        .functions = storage.functions.count(),
        .types = storage.type_count,
        .base_types = storage.base_types,
        .size_limit = std.math.maxInt(usize),
    } else null;

    const input: Input = .{
        .functions = ptrOrVal(@FieldType(Input, "functions"), &functions),
        .base = ptrOrVal(@FieldType(Input, "base"), &base),
        .suffix = if (separate != null) ptrOrVal(@typeInfo(@FieldType(Input, "suffix")).optional.child, &suffix) else null,
        .maximum_count = std.math.maxInt(u32),
        .coverage = if (borrowed) |*comparison| zx.columns.pointer(@typeInfo(@FieldType(Input, "coverage")).optional.child, comparison) else null,
        .shared = if (shared_view) |*view| ptrOrVal(@typeInfo(@FieldType(Input, "shared")).optional.child, view) else null,
    };

    const selected = rule.executeCanonical(scratch.allocator(), input) catch |err| switch (err) {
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

        if (@typeInfo(@TypeOf(a)) == .@"struct") {
            if (!sameView(a, b)) return false;
        } else if (a.len != b.len or (a.len != 0 and a.ptr != b.ptr)) {
            return false;
        }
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

    const input: rule.ValueInput = .{
        .first = first,
        .count = count,
        .prefix = prefix,
        .types = types,
        .native_modules = native_modules,
    };

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const result = zx.columns.invoke(rule.executeCanonical, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return zx.columns.view(Range, result orelse return error.OutOfMemory);
}
